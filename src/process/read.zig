//! Reads one process from /proc/<pid>: its memory, CPU time, state, name and command line.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const utils = @import("../utils.zig");
const Users = @import("../users.zig").Users;
const Process = @import("../process.zig").Process;
const ProcessTime = @import("../process.zig").ProcessTime;

/// The kernel cuts `Name` in /proc/<pid>/status to this many bytes.
const MAX_NAME_LEN = 15;

/// Command lines are cut to this many bytes, so helpers with long arguments
/// (browsers, Electron) don't bloat every sample.
const MAX_COMMAND_LEN = 256;

/// Clock ticks per second in /proc/<pid>/stat. Fixed at 100 on every Linux
/// architecture userspace sees, whatever the kernel's internal HZ.
pub const USER_HZ = 100;

/// Null when the process has exited, or has no memory of its own (kernel threads).
pub fn readProcess(
    arena: Allocator,
    io: Io,
    proc: Io.Dir,
    pid: u32,
    users: *const Users,
) Allocator.Error!?Process {
    var status_buffer: [8192]u8 = undefined;
    const status = readProcFile(io, proc, pid, "status", &status_buffer) orelse return null;

    const fields = parseStatus(status) orelse return null;

    // PSS splits shared pages between processes, so summing a browser's many
    // processes doesn't count them repeatedly. Other users' processes only
    // expose RSS.
    const kib = readPss(io, proc, pid) orelse fields.rss_kib orelse return null;
    if (kib == 0) return null;

    var stat_buffer: [1024]u8 = undefined;
    const process_stat = readProcFile(io, proc, pid, "stat", &stat_buffer) orelse return null;
    const stat = parseProcessStat(process_stat) orelse return null;

    const exe = try readExe(arena, io, proc, pid);

    // Other users' processes also expose their command line.
    var cmdline_buffer: [1024]u8 = undefined;
    const cmdline = readProcFile(io, proc, pid, "cmdline", &cmdline_buffer);

    return .{
        .pid = pid,
        .name = try printableName(arena, getFullProgramName(fields.name, exe, cmdline)),
        .ppid = fields.ppid,
        .exe = exe,
        .kib = kib,
        .time = stat.time,
        .user = users.getUserName(fields.uid) orelse try std.fmt.allocPrint(arena, "{d}", .{fields.uid}),
        .state = stat.state,
        .command = try printableCommand(arena, cmdline orelse ""),
    };
}

const StatusFields = struct {
    /// The kernel's name, cut to MAX_NAME_LEN bytes.
    name: []const u8,
    ppid: u32,
    /// The real uid, which owns the process.
    uid: u32,
    /// Resident memory, the fallback when smaps_rollup can't be read.
    rss_kib: ?u64,
};

/// Parses /proc/<pid>/status. Null when Name, PPid or Uid is missing or not a
/// number; the Uid line holds real, effective, saved and filesystem ids, and
/// only the first, the real one, is read.
fn parseStatus(status: []const u8) ?StatusFields {
    const name = utils.field(status, "Name") orelse return null;
    const ppid = std.fmt.parseInt(
        u32,
        utils.field(status, "PPid") orelse return null,
        10,
    ) catch return null;
    const uids = utils.field(status, "Uid") orelse return null;
    const uid = std.fmt.parseInt(
        u32,
        uids[0 .. std.mem.findAny(u8, uids, " \t") orelse uids.len],
        10,
    ) catch return null;
    return .{
        .name = name,
        .ppid = ppid,
        .uid = uid,
        .rss_kib = utils.kibField(status, "VmRSS"),
    };
}

const ProcessStat = struct {
    state: u8,
    time: ProcessTime,
};

/// Parses /proc/<pid>/stat. The name, in parentheses, may itself hold spaces
/// and ')', so fields are counted from the last ')'.
fn parseProcessStat(stat: []const u8) ?ProcessStat {
    const name_end = std.mem.findScalarLast(u8, stat, ')') orelse return null;
    var fields = std.mem.tokenizeScalar(u8, stat[name_end + 1 ..], ' ');
    var result: ProcessStat = .{ .state = 0, .time = .{} };
    // Numbered as in proc(5): the state, right after the name, is field 3.
    var number: usize = 3;
    while (fields.next()) |value| : (number += 1) {
        switch (number) {
            3 => {
                if (value.len != 1 or !std.ascii.isAlphabetic(value[0])) return null;
                result.state = value[0];
            },
            // utime and stime.
            14, 15 => result.time.ticks += std.fmt.parseInt(u64, value, 10) catch return null,
            // starttime.
            22 => {
                result.time.start = std.fmt.parseInt(u64, value, 10) catch return null;
                return result;
            },
            else => {},
        }
    }
    return null;
}

/// Clock ticks since boot, from the first field of /proc/uptime.
pub fn parseUptime(uptime: []const u8) !u64 {
    const text = uptime[0 .. std.mem.findAny(u8, uptime, " \n") orelse uptime.len];
    const seconds = std.fmt.parseFloat(f64, text) catch return error.InvalidUptime;
    if (!std.math.isFinite(seconds) or seconds < 0) return error.InvalidUptime;
    return @intFromFloat(seconds * USER_HZ);
}

/// The arguments in /proc/<pid>/cmdline, separated by NULs, joined with
/// spaces and cut to MAX_COMMAND_LEN bytes without splitting a character.
fn printableCommand(
    arena: Allocator,
    cmdline: []const u8,
) Allocator.Error![]const u8 {
    var end = @min(cmdline.len, MAX_COMMAND_LEN);
    // Back off continuation bytes (10xxxxxx), so the cut lands on a character.
    if (end < cmdline.len) {
        while (end > 0 and cmdline[end] & 0xc0 == 0x80) end -= 1;
    }
    const command = try printableName(arena, cmdline[0..end]);
    for (command) |*byte| {
        if (byte.* == 0) byte.* = ' ';
    }
    return std.mem.trimEnd(u8, command, " ");
}

fn procPath(
    buffer: *[32]u8,
    pid: u32,
    file: []const u8,
) []const u8 {
    return std.fmt.bufPrint(
        buffer,
        "{d}/{s}",
        .{ pid, file },
    ) catch unreachable;
}

/// `/proc/<pid>/<file>` read into `buffer`. Null when it can't be read, as when
/// the process has exited or the kernel denies it.
fn readProcFile(
    io: Io,
    proc: Io.Dir,
    pid: u32,
    file: []const u8,
    buffer: []u8,
) ?[]const u8 {
    var path_buffer: [32]u8 = undefined;
    return proc.readFile(io, procPath(&path_buffer, pid, file), buffer) catch null;
}

/// Where the /proc/<pid>/exe link points. Null when it can't be read, as for
/// other users' processes.
fn readExe(
    arena: Allocator,
    io: Io,
    proc: Io.Dir,
    pid: u32,
) Allocator.Error!?[]const u8 {
    var path_buffer: [32]u8 = undefined;
    var exe_buffer: [Io.Dir.max_path_bytes]u8 = undefined;
    const len = proc.readLink(io, procPath(&path_buffer, pid, "exe"), &exe_buffer) catch return null;
    return try arena.dupe(u8, exe_buffer[0..len]);
}

fn readPss(
    io: Io,
    proc: Io.Dir,
    pid: u32,
) ?u64 {
    var buffer: [4096]u8 = undefined;
    const rollup = readProcFile(io, proc, pid, "smaps_rollup", &buffer) orelse return null;
    return utils.kibField(rollup, "Pss");
}

/// `name` as /proc reports it, or its uncut form when the kernel cut it: the
/// file name of the executable or of a command line argument (a script run by
/// an interpreter), when it begins with `name`.
fn getFullProgramName(
    name: []const u8,
    exe: ?[]const u8,
    cmdline: ?[]const u8,
) []const u8 {
    if (name.len < MAX_NAME_LEN) return name;
    if (exe) |path| if (extractName(name, path)) |full| return full;

    var args = std.mem.splitScalar(u8, cmdline orelse "", 0);
    while (args.next()) |arg| if (extractName(name, arg)) |full| return full;

    return name;
}

/// The file name of `path`, when it extends the cut `name`.
fn extractName(name: []const u8, path: []const u8) ?[]const u8 {
    const file = std.fs.path.basename(path);
    // Programs that rewrite their command line as a title use spaces
    // ("systemd-userwork: waiting..."); that is not a file name.
    if (std.mem.findScalar(u8, file, ' ') != null) return null;
    return if (file.len > name.len and std.mem.startsWith(u8, file, name)) file else null;
}

/// Process names are arbitrary bytes, but JSON strings must be UTF-8.
fn printableName(
    arena: Allocator,
    name: []const u8,
) Allocator.Error![]u8 {
    const copy = try arena.dupe(u8, name);
    if (!std.unicode.utf8ValidateSlice(copy)) {
        // Replace every non-ASCII byte, which always leaves valid UTF-8.
        for (copy) |*byte| {
            if (byte.* >= 0x80) byte.* = '?';
        }
    }
    return copy;
}

test "state and cpu time are parsed from after the name" {
    // Field 3 is the state; 14, 15 and 22 are utime, stime and starttime.
    const stat = "333005 (cat) R 333003 333003 333003 0 -1 4194304 95 0 0 0 7 3 0 0 20 0 1 0 27929618 6389760 512\n";
    try std.testing.expectEqual(ProcessStat{ .state = 'R', .time = .{ .start = 27929618, .ticks = 10 } }, parseProcessStat(stat));
    // Names may hold spaces, parentheses and numbers.
    const odd = "42 (a) 1 2 (x) S 1 1 1 0 -1 0 0 0 0 0 5 6 0 0 20 0 1 0 99 0 0\n";
    try std.testing.expectEqual(ProcessStat{ .state = 'S', .time = .{ .start = 99, .ticks = 11 } }, parseProcessStat(odd));
    // Cut short, not numbers, or not a state letter.
    try std.testing.expectEqual(null, parseProcessStat(""));
    try std.testing.expectEqual(null, parseProcessStat("1 (cat) R 1 1 1 0 -1 0 0 0 0 0 7 3"));
    try std.testing.expectEqual(null, parseProcessStat("1 (cat) R 1 1 1 0 -1 0 0 0 0 0 x 3 0 0 20 0 1 0 5 0"));
    try std.testing.expectEqual(null, parseProcessStat("1 (cat) 7 1 1 1 0 -1 0 0 0 0 0 7 3 0 0 20 0 1 0 5 0"));
}

test "uptime is read in clock ticks" {
    try std.testing.expectEqual(1234567, try parseUptime("12345.67 54321.00\n"));
    for ([_][]const u8{ "", "x 1.00\n", "-1.00 1.00\n", "inf 1.00\n" }) |uptime| {
        try std.testing.expectError(error.InvalidUptime, parseUptime(uptime));
    }
}

test "command lines are joined with spaces and cut on a character" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    try std.testing.expectEqualStrings(
        "/usr/bin/foot --server",
        try printableCommand(arena, "/usr/bin/foot\x00--server\x00"),
    );
    try std.testing.expectEqualStrings("", try printableCommand(arena, ""));
    // Bytes that aren't UTF-8 are replaced, like names.
    try std.testing.expectEqualStrings("a?b", try printableCommand(arena, "a\xffb\x00"));

    // "ñ" is two bytes; cutting between them would leave invalid UTF-8.
    const a: [MAX_COMMAND_LEN]u8 = @splat('a');
    const long = a[0 .. MAX_COMMAND_LEN - 1] ++ "ññ";
    try std.testing.expectEqualStrings(a[0 .. MAX_COMMAND_LEN - 1], try printableCommand(arena, long));
    const fits = a[0 .. MAX_COMMAND_LEN - 2] ++ "ññ";
    try std.testing.expectEqualStrings(a[0 .. MAX_COMMAND_LEN - 2] ++ "ñ", try printableCommand(arena, fits));
}

test "cut names are completed from the executable or the command line" {
    const cut = "xdg-desktop-por";
    // Short names are never cut.
    try std.testing.expectEqualStrings("foot", getFullProgramName("foot", "/usr/bin/footclient", null));
    // The executable comes first.
    try std.testing.expectEqualStrings(
        "xdg-desktop-portal-hyprland",
        getFullProgramName(cut, "/usr/lib/xdg-desktop-portal-hyprland", "/usr/lib/xdg-desktop-portal\x00"),
    );
    // A binary replaced while running is reported as deleted: the command line
    // still has its path.
    try std.testing.expectEqualStrings(
        "xdg-desktop-portal",
        getFullProgramName(cut, "/usr/lib/xdg-desktop-portal (deleted)", "/usr/lib/xdg-desktop-portal\x00"),
    );
    try std.testing.expectEqualStrings(cut, getFullProgramName(cut, "/usr/lib/xdg-desktop-portal (deleted)", null));
    // Other users' processes: no executable, but a command line.
    try std.testing.expectEqualStrings(
        "dbus-broker-launch",
        getFullProgramName("dbus-broker-lau", null, "/usr/bin/dbus-broker-launch\x00--scope\x00user\x00"),
    );
    // A script: the interpreter is the executable, the script an argument.
    try std.testing.expectEqualStrings(
        "omarchy-launch-walker",
        getFullProgramName("omarchy-launch-", "/usr/bin/bash", "/bin/bash\x00/usr/bin/omarchy-launch-walker\x00"),
    );
    // Nothing that extends the name: keep it.
    try std.testing.expectEqualStrings(
        "Isolated Web Co",
        getFullProgramName("Isolated Web Co", "/usr/lib/firefox/firefox-bin", "/usr/lib/firefox/firefox-bin\x00-contentproc\x00"),
    );
    try std.testing.expectEqualStrings(
        "systemd-userwor",
        getFullProgramName("systemd-userwor", null, "systemd-userwork: waiting...\x00"),
    );
    try std.testing.expectEqualStrings(cut, getFullProgramName(cut, null, null));
}

test "names that are not UTF-8 are made printable" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try std.testing.expectEqualStrings("a?b", try printableName(arena, "a\xffb"));
    try std.testing.expectEqualStrings("ñandú", try printableName(arena, "ñandú"));
}

test "status fields are read, with the real uid first" {
    const status =
        "Name:\tfirefox\n" ++
        "State:\tS (sleeping)\n" ++
        "PPid:\t1200\n" ++
        "Uid:\t1000\t1001\t1002\t1003\n" ++
        "VmRSS:\t  4096 kB\n";
    const fields = parseStatus(status).?;
    try std.testing.expectEqualStrings("firefox", fields.name);
    try std.testing.expectEqual(1200, fields.ppid);
    try std.testing.expectEqual(1000, fields.uid);
    try std.testing.expectEqual(4096, fields.rss_kib);
}

test "status without VmRSS keeps the fields and no rss" {
    const status = "Name:\tkthreadd\nPPid:\t0\nUid:\t0\t0\t0\t0\n";
    const fields = parseStatus(status).?;
    try std.testing.expectEqual(0, fields.uid);
    try std.testing.expectEqual(null, fields.rss_kib);
}

test "status with a missing or non-numeric field is rejected" {
    try std.testing.expectEqual(null, parseStatus("PPid:\t1\nUid:\t1000\t1000\n"));
    try std.testing.expectEqual(null, parseStatus("Name:\tx\nUid:\t1000\t1000\n"));
    try std.testing.expectEqual(null, parseStatus("Name:\tx\nPPid:\t1\n"));
    try std.testing.expectEqual(null, parseStatus("Name:\tx\nPPid:\tone\nUid:\t1000\n"));
    try std.testing.expectEqual(null, parseStatus("Name:\tx\nPPid:\t1\nUid:\troot\n"));
    try std.testing.expectEqual(null, parseStatus(""));
}
