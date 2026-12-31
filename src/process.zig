//! Per-program memory and CPU use, from /proc/<pid>.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const utils = @import("utils.zig");
const Users = @import("users.zig").Users;
const assert = std.debug.assert;

/// The kernel cuts `Name` in /proc/<pid>/status to this many bytes.
const MAX_NAME_LEN = 15;

/// Command lines are cut to this many bytes, so helpers with long arguments
/// (browsers, Electron) don't bloat every sample.
const MAX_COMMAND_LEN = 256;

/// Clock ticks per second in /proc/<pid>/stat. Fixed at 100 on every Linux
/// architecture userspace sees, whatever the kernel's internal HZ.
const USER_HZ = 100;

const UPTIME = "/proc/uptime";

/// Closing any of these takes down the bar or the whole session.
const SESSION_PROGRAMS = [_][]const u8{
    "systemd",
    "dbus-broker",
    "dbus-broker-launch",
    "dbus-daemon",
    "start-hyprland",
    "Hyprland",
    "Xwayland",
    "quickshell",
};

fn moreMemory(comptime T: type) fn (void, T, T) bool {
    comptime assert(@hasField(T, "kib"));
    return struct {
        fn compare(_: void, a: T, b: T) bool {
            return a.kib > b.kib;
        }
    }.compare;
}

pub const Program = struct {
    name: []const u8,
    kib: u64,
    pids: []const u32,
    /// Busy fraction of the whole machine since the previous sample, 0 to 1,
    /// like the total in /proc/stat. 0 until `Sample.compareWith` measures it.
    cpu: f64 = 0,
    /// Every process counted in `kib`, helpers included, largest first by memory.
    details: []const Process,
};

const Process = struct {
    pid: u32,
    name: []const u8,
    ppid: u32,
    /// Null when the process belongs to another user.
    exe: ?[]const u8,
    kib: u64,
    time: ProcessTime = .{},
    /// Name of the real user, or its uid when it has none.
    user: []const u8 = "",
    /// The letter in /proc/<pid>/stat: R running, S sleeping, D waiting on I/O…
    state: u8 = 'S',
    /// Arguments separated by spaces, cut to MAX_COMMAND_LEN bytes. Empty when
    /// the process has cleared it.
    command: []const u8 = "",
    /// Seconds since it started.
    age: u64 = 0,

    /// Only what the card shows; ui/ProgramDetails.qml reads these by name.
    pub fn jsonStringify(process: Process, json: anytype) !void {
        try json.write(.{
            .pid = process.pid,
            .user = process.user,
            // A string, as a lone u8 would be written as a number.
            .state = @as([]const u8, &.{process.state}),
            .command = process.command,
            .age = process.age,
            .kib = process.kib,
        });
    }
};

/// CPU time a process has used since it started, in clock ticks.
const ProcessTime = struct {
    /// When it started, so a reused pid isn't taken for the same process.
    start: u64 = 0,
    /// User plus system time.
    ticks: u64 = 0,

    /// Fraction of `elapsed` ticks, from 0 to 1, spent since `before`: the same
    /// pid in the previous sample. A process that is new, or whose pid was
    /// reused, counts as 0.
    fn busySince(now: ProcessTime, before: ?ProcessTime, elapsed: u64) f64 {
        const previous = before orelse return 0;
        if (previous.start != now.start or elapsed == 0) return 0;
        const ticks = @min(now.ticks -| previous.ticks, elapsed);
        return @as(f64, @floatFromInt(ticks)) / @as(f64, @floatFromInt(elapsed));
    }
};

pub const ProcessMap = std.AutoHashMapUnmanaged(u32, Process);

pub const Sample = struct {
    /// Largest first.
    programs: []Program,
    /// Every process read, to compare CPU times with in the next sample.
    processes: ProcessMap,

    /// Sets each program's CPU use since `before`, the previous sample, taken
    /// `elapsed` total CPU ticks ago.
    pub fn compareWith(now: *Sample, before: *const Sample, elapsed: u64) void {
        for (now.programs) |*program| {
            program.cpu = 0;
            for (program.details) |process| {
                const previous = if (before.processes.get(process.pid)) |p| p.time else null;
                program.cpu += process.time.busySince(previous, elapsed);
            }
        }
    }
};

/// Returns the running programs, largest first by memory, each with its processes.
pub fn getPrograms(
    arena: Allocator,
    io: Io,
    users: *const Users,
) !Sample {
    var uptime_buffer: [128]u8 = undefined;
    const uptime = try parseUptime(try Io.Dir.cwd().readFile(io, UPTIME, &uptime_buffer));

    var proc = try Io.Dir.cwd().openDir(io, "/proc", .{ .iterate = true });
    defer proc.close(io);

    var processes: ProcessMap = .empty;
    var entries = proc.iterate();

    // Read every process. Entries that aren't a pid, and processes that can't
    // be read, are skipped.
    while (try entries.next(io)) |entry| {
        const pid = std.fmt.parseInt(u32, entry.name, 10) catch continue;
        var process = try readProcess(arena, io, proc, pid, users) orelse continue;
        process.age = (uptime -| process.time.start) / USER_HZ;
        try processes.put(arena, pid, process);
    }
    return .{
        .programs = try groupByProgram(arena, &processes),
        .processes = processes,
    };
}

/// Null when the process has exited, or has no memory of its own (kernel threads).
fn readProcess(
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
fn parseUptime(uptime: []const u8) !u64 {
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

fn groupByProgram(
    arena: Allocator,
    processes: *const ProcessMap,
) Allocator.Error![]Program {
    const Total = struct {
        kib: u64 = 0,
        pids: std.ArrayList(u32) = .empty,
        details: std.ArrayList(Process) = .empty,
    };
    var totals: std.StringHashMapUnmanaged(Total) = .empty;
    var all = processes.iterator();
    // Group processes by program: add up their memory, and collect the pids
    // that close it. Only main processes are collected, as helpers go with
    // them.
    while (all.next()) |entry| {
        const process = entry.value_ptr.*;
        const name = programName(processes, process);
        const total = try totals.getOrPutValue(arena, name, .{});
        total.value_ptr.kib += process.kib;
        try total.value_ptr.details.append(arena, process);

        // Without an exe it is another user's process, which we can't signal.
        if (process.exe != null and !isSessionProgram(name) and
            sameProgramParent(processes, process) == null)
        {
            try total.value_ptr.pids.append(arena, process.pid);
        }
    }

    var programs: std.ArrayList(Program) = .empty;
    var it = totals.iterator();
    // Turn the map into a list, since a map can't be sorted.
    while (it.next()) |total| {
        const details = total.value_ptr.details.items;
        std.mem.sort(Process, details, {}, moreMemory(Process));
        try programs.append(arena, .{
            .name = total.key_ptr.*,
            .kib = total.value_ptr.kib,
            .pids = total.value_ptr.pids.items,
            .details = details,
        });
    }
    std.mem.sort(Program, programs.items, {}, moreMemory(Program));
    return programs.items;
}

/// Helpers running their parent's binary count as the parent's program
/// (Firefox names its children "Isolated Web Co" and the like).
fn programName(
    processes: *const ProcessMap,
    process: Process,
) []const u8 {
    var current = process;
    // Climb to the topmost ancestor running the same executable.
    // Bounded because /proc isn't read atomically: reused pids could form a loop.
    for (0..64) |_| {
        current = sameProgramParent(processes, current) orelse break;
    }
    return current.name;
}

/// The parent, when it runs the same executable.
fn sameProgramParent(processes: *const ProcessMap, process: Process) ?Process {
    const exe = process.exe orelse return null;
    const parent = processes.get(process.ppid) orelse return null;
    return if (std.mem.eql(u8, exe, parent.exe orelse return null)) parent else null;
}

fn isSessionProgram(name: []const u8) bool {
    // Names must match exactly, uncut as `fullName` returns them.
    for (SESSION_PROGRAMS) |program| {
        if (std.mem.eql(u8, name, program)) return true;
    }
    return false;
}

fn putProcess(arena: Allocator, processes: *ProcessMap, process: Process) !void {
    try processes.put(arena, process.pid, process);
}

test "helpers count towards their parent's program" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var processes: ProcessMap = .empty;
    try putProcess(arena, &processes, .{
        .pid = 1,
        .name = "systemd",
        .ppid = 0,
        .exe = null,
        .kib = 5,
    });
    try putProcess(arena, &processes, .{
        .pid = 10,
        .name = "firefox",
        .ppid = 1,
        .exe = "/usr/lib/firefox",
        .kib = 100,
    });
    try putProcess(arena, &processes, .{
        .pid = 11,
        .name = "Isolated Web Co",
        .ppid = 10,
        .exe = "/usr/lib/firefox",
        .kib = 200,
    });
    try putProcess(arena, &processes, .{
        .pid = 12,
        .name = "bash",
        .ppid = 10,
        .exe = "/usr/bin/bash",
        .kib = 20,
    });
    try putProcess(arena, &processes, .{
        .pid = 13,
        .name = "foot",
        .ppid = 1,
        .exe = "/usr/bin/foot",
        .kib = 30,
    });

    const top = try groupByProgram(arena, &processes);
    try std.testing.expectEqual(4, top.len);
    try std.testing.expectEqualStrings("firefox", top[0].name);
    try std.testing.expectEqual(300, top[0].kib);
    try std.testing.expectEqual(2, top[0].details.len);
    try std.testing.expectEqualStrings("foot", top[1].name);
    try std.testing.expectEqual(1, top[1].details.len);
    try std.testing.expectEqualStrings("bash", top[2].name);
    try std.testing.expectEqualStrings("systemd", top[3].name);
}

test "only the main processes of closable programs are listed" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var processes: ProcessMap = .empty;
    try putProcess(arena, &processes, .{ .pid = 10, .name = "firefox", .ppid = 1, .exe = "/firefox", .kib = 400 });
    try putProcess(arena, &processes, .{ .pid = 11, .name = "Web Content", .ppid = 10, .exe = "/firefox", .kib = 100 });
    // Two separate instances of one program.
    try putProcess(arena, &processes, .{ .pid = 20, .name = "bash", .ppid = 1, .exe = "/bash", .kib = 200 });
    try putProcess(arena, &processes, .{ .pid = 21, .name = "bash", .ppid = 1, .exe = "/bash", .kib = 200 });
    // Another user's, and part of the session.
    try putProcess(arena, &processes, .{ .pid = 30, .name = "dockerd", .ppid = 1, .exe = null, .kib = 300 });
    try putProcess(arena, &processes, .{ .pid = 40, .name = "Hyprland", .ppid = 1, .exe = "/Hyprland", .kib = 50 });

    const top = try groupByProgram(arena, &processes);
    try std.testing.expectEqual(4, top.len);
    try std.testing.expectEqualStrings("firefox", top[0].name);
    try std.testing.expectEqualSlices(u32, &.{10}, top[0].pids);
    // Helpers can't be closed on their own, but are still counted.
    try std.testing.expectEqual(2, top[0].details.len);
    try std.testing.expectEqualStrings("bash", top[1].name);
    try std.testing.expectEqual(2, top[1].pids.len);
    try std.testing.expectEqualStrings("dockerd", top[2].name);
    try std.testing.expectEqual(0, top[2].pids.len);
    try std.testing.expectEqualStrings("Hyprland", top[3].name);
    try std.testing.expectEqual(0, top[3].pids.len);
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

test "a program lists each of its processes, largest first" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var processes: ProcessMap = .empty;
    try putProcess(arena, &processes, .{ .pid = 10, .name = "firefox", .ppid = 1, .exe = "/firefox", .kib = 100, .user = "luis", .state = 'S', .command = "/firefox", .age = 60 });
    try putProcess(arena, &processes, .{ .pid = 11, .name = "Web Content", .ppid = 10, .exe = "/firefox", .kib = 300, .user = "luis", .state = 'R', .command = "/firefox -contentproc", .age = 30 });
    try putProcess(arena, &processes, .{ .pid = 20, .name = "bash", .ppid = 1, .exe = "/bash", .kib = 50 });

    const top = try groupByProgram(arena, &processes);
    try std.testing.expectEqualStrings("firefox", top[0].name);
    try std.testing.expectEqual(2, top[0].details.len);
    const first = top[0].details[0];
    try std.testing.expectEqual(11, first.pid);
    try std.testing.expectEqualStrings("luis", first.user);
    try std.testing.expectEqual('R', first.state);
    try std.testing.expectEqualStrings("/firefox -contentproc", first.command);
    try std.testing.expectEqual(30, first.age);
    try std.testing.expectEqual(300, first.kib);
    try std.testing.expectEqual(10, top[0].details[1].pid);
    try std.testing.expectEqual(1, top[1].details.len);
}

test "a process is written with only the fields the card reads" {
    const process: Process = .{
        .pid = 10,
        .name = "firefox",
        .ppid = 1,
        .exe = "/firefox",
        .kib = 100,
        .time = .{ .start = 5, .ticks = 7 },
        .user = "luis",
        .state = 'R',
        .command = "/firefox",
        .age = 60,
    };
    var buffer: [256]u8 = undefined;
    var out: Io.Writer = .fixed(&buffer);
    try std.json.Stringify.value(process, .{}, &out);
    try std.testing.expectEqualStrings(
        \\{"pid":10,"user":"luis","state":"R","command":"/firefox","age":60,"kib":100}
    , out.buffered());
}

test "cpu use compares each pid with the same process before" {
    const before: ProcessTime = .{ .start = 100, .ticks = 50 };
    try std.testing.expectApproxEqAbs(0.25, ProcessTime.busySince(.{ .start = 100, .ticks = 150 }, before, 400), 1e-9);
    // New this sample.
    try std.testing.expectEqual(0, ProcessTime.busySince(.{ .start = 100, .ticks = 150 }, null, 400));
    // The pid was reused by a process that started later.
    try std.testing.expectEqual(0, ProcessTime.busySince(.{ .start = 300, .ticks = 150 }, before, 400));
    // Never past the whole machine, nor below 0.
    try std.testing.expectEqual(1, ProcessTime.busySince(.{ .start = 100, .ticks = 900 }, before, 400));
    try std.testing.expectEqual(0, ProcessTime.busySince(.{ .start = 100, .ticks = 10 }, before, 400));
    try std.testing.expectEqual(0, ProcessTime.busySince(.{ .start = 100, .ticks = 150 }, before, 0));
}

test "a program's cpu use adds up its processes" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var before: ProcessMap = .empty;
    try putProcess(arena, &before, .{ .pid = 10, .name = "firefox", .ppid = 1, .exe = "/firefox", .kib = 1, .time = .{ .start = 5, .ticks = 100 } });
    try putProcess(arena, &before, .{ .pid = 11, .name = "Web Content", .ppid = 10, .exe = "/firefox", .kib = 1, .time = .{ .start = 6, .ticks = 100 } });
    try putProcess(arena, &before, .{ .pid = 20, .name = "bash", .ppid = 1, .exe = "/bash", .kib = 1, .time = .{ .start = 7, .ticks = 0 } });

    var now: ProcessMap = .empty;
    try putProcess(arena, &now, .{ .pid = 10, .name = "firefox", .ppid = 1, .exe = "/firefox", .kib = 1, .time = .{ .start = 5, .ticks = 200 } });
    try putProcess(arena, &now, .{ .pid = 11, .name = "Web Content", .ppid = 10, .exe = "/firefox", .kib = 1, .time = .{ .start = 6, .ticks = 300 } });
    // Started since: counts as 0 until the next sample.
    try putProcess(arena, &now, .{ .pid = 12, .name = "Web Content", .ppid = 10, .exe = "/firefox", .kib = 1, .time = .{ .start = 9, .ticks = 50 } });
    // Pid 20 now belongs to another program.
    try putProcess(arena, &now, .{ .pid = 20, .name = "foot", .ppid = 1, .exe = "/foot", .kib = 2, .time = .{ .start = 8, .ticks = 400 } });

    const previous: Sample = .{ .programs = &.{}, .processes = before };
    var sample: Sample = .{ .programs = try groupByProgram(arena, &now), .processes = now };
    sample.compareWith(&previous, 1000);
    const top = sample.programs;
    try std.testing.expectEqual(2, top.len);
    try std.testing.expectEqualStrings("firefox", top[0].name);
    try std.testing.expectApproxEqAbs(0.3, top[0].cpu, 1e-9);
    try std.testing.expectEqualStrings("foot", top[1].name);
    try std.testing.expectEqual(0, top[1].cpu);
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
