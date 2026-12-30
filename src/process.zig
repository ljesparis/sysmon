//! Per-program memory and CPU use, from /proc/<pid>.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const utils = @import("utils.zig");

/// The kernel cuts `Name` in /proc/<pid>/status to this many bytes.
const MAX_NAME_LEN = 15;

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

pub const Program = struct {
    name: []const u8,
    kib: u64,
    pids: []const u32,
    /// Every process counted in `kib`, helpers included.
    processes: u32,
    /// Busy fraction of the whole machine since the previous sample, 0 to 1,
    /// like the total in /proc/stat.
    cpu: f64,

    fn moreMemory(_: void, a: Program, b: Program) bool {
        return a.kib > b.kib;
    }
};

const Process = struct {
    name: []const u8,
    ppid: u32,
    /// Null when the process belongs to another user.
    exe: ?[]const u8,
    kib: u64,
    time: ProcessTime = .{},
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
    programs: []const Program,
    /// Every process read, to compare CPU times with in the next sample.
    processes: ProcessMap,
};

/// Every program with memory of its own, largest first. Its CPU use is
/// measured against `before`, the previous sample's processes, `elapsed` total
/// CPU ticks ago. Allocates freely from `arena`, which the caller is expected to
/// reset, but not before the next sample has been compared with this one.
pub fn getPrograms(
    arena: Allocator,
    io: Io,
    before: *const ProcessMap,
    elapsed: u64,
) !Sample {
    var proc = try Io.Dir.cwd().openDir(io, "/proc", .{ .iterate = true });
    defer proc.close(io);

    var processes: ProcessMap = .empty;
    var entries = proc.iterate();

    // Read every process. Entries that aren't a pid, and processes that can't
    // be read, are skipped.
    while (try entries.next(io)) |entry| {
        const pid = std.fmt.parseInt(u32, entry.name, 10) catch continue;
        const process = try readProcess(arena, io, proc, pid) orelse continue;
        try processes.put(arena, pid, process);
    }
    return .{
        .programs = try groupByProgram(arena, &processes, before, elapsed),
        .processes = processes,
    };
}

/// Null when the process has exited, or has no memory of its own (kernel threads).
fn readProcess(
    arena: Allocator,
    io: Io,
    proc: Io.Dir,
    pid: u32,
) Allocator.Error!?Process {
    var path_buffer: [32]u8 = undefined;
    var status_buffer: [8192]u8 = undefined;
    const status = proc.readFile(
        io,
        procPath(&path_buffer, pid, "status"),
        &status_buffer,
    ) catch return null;

    const name = utils.field(status, "Name") orelse return null;
    const ppid = std.fmt.parseInt(
        u32,
        utils.field(status, "PPid") orelse return null,
        10,
    ) catch return null;

    // PSS splits shared pages between processes, so summing a browser's many
    // processes doesn't count them repeatedly. Other users' processes only
    // expose RSS.
    const kib = readPss(io, proc, pid) orelse utils.kibField(status, "VmRSS") orelse return null;
    if (kib == 0) return null;

    var stat_buffer: [1024]u8 = undefined;
    const process_stat = proc.readFile(
        io,
        procPath(&path_buffer, pid, "stat"),
        &stat_buffer,
    ) catch return null;
    const time = parseProcessTime(process_stat) orelse return null;

    var exe_buffer: [Io.Dir.max_path_bytes]u8 = undefined;
    const exe: ?[]const u8 = if (proc.readLink(io, procPath(
        &path_buffer,
        pid,
        "exe",
    ), &exe_buffer)) |len|
        try arena.dupe(u8, exe_buffer[0..len])
    else |_|
        null;

    // Only a cut name needs the command line, which other users' processes
    // also expose.
    var cmdline_buffer: [1024]u8 = undefined;
    const cmdline: ?[]const u8 = if (name.len >= MAX_NAME_LEN) proc.readFile(
        io,
        procPath(&path_buffer, pid, "cmdline"),
        &cmdline_buffer,
    ) catch null else null;

    return .{
        .name = try printableName(arena, getFullProgramName(name, exe, cmdline)),
        .ppid = ppid,
        .exe = exe,
        .kib = kib,
        .time = time,
    };
}

/// Parses /proc/<pid>/stat. The name, in parentheses, may itself hold spaces
/// and ')', so fields are counted from the last ')'.
fn parseProcessTime(stat: []const u8) ?ProcessTime {
    const name_end = std.mem.findScalarLast(u8, stat, ')') orelse return null;
    var fields = std.mem.tokenizeScalar(u8, stat[name_end + 1 ..], ' ');
    var time: ProcessTime = .{};
    // Numbered as in proc(5): the state, right after the name, is field 3.
    var number: usize = 3;
    while (fields.next()) |value| : (number += 1) {
        switch (number) {
            // utime and stime.
            14, 15 => time.ticks += std.fmt.parseInt(u64, value, 10) catch return null,
            // starttime.
            22 => {
                time.start = std.fmt.parseInt(u64, value, 10) catch return null;
                return time;
            },
            else => {},
        }
    }
    return null;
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

fn readPss(
    io: Io,
    proc: Io.Dir,
    pid: u32,
) ?u64 {
    var path_buffer: [32]u8 = undefined;
    var buffer: [4096]u8 = undefined;
    const rollup = proc.readFile(
        io,
        procPath(&path_buffer, pid, "smaps_rollup"),
        &buffer,
    ) catch return null;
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
) Allocator.Error![]const u8 {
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
    before: *const ProcessMap,
    elapsed: u64,
) Allocator.Error![]const Program {
    const Total = struct {
        kib: u64 = 0,
        cpu: f64 = 0,
        processes: u32 = 0,
        pids: std.ArrayList(u32) = .empty,
    };
    var totals: std.StringHashMapUnmanaged(Total) = .empty;
    var all = processes.iterator();
    // Group processes by program: add up their memory and CPU, and collect the
    // pids that close it. Only main processes are collected, as helpers go with
    // them.
    while (all.next()) |entry| {
        const process = entry.value_ptr.*;
        const name = programName(processes, process);
        const total = try totals.getOrPutValue(arena, name, .{});
        total.value_ptr.kib += process.kib;
        const previous = if (before.get(entry.key_ptr.*)) |p| p.time else null;
        total.value_ptr.cpu += process.time.busySince(previous, elapsed);
        total.value_ptr.processes += 1;

        // Without an exe it is another user's process, which we can't signal.
        if (process.exe != null and !isSessionProgram(name) and
            sameProgramParent(processes, process) == null)
        {
            try total.value_ptr.pids.append(arena, entry.key_ptr.*);
        }
    }

    var programs: std.ArrayList(Program) = .empty;
    var it = totals.iterator();
    // Turn the map into a list, since a map can't be sorted.
    while (it.next()) |total| {
        try programs.append(arena, .{
            .name = total.key_ptr.*,
            .kib = total.value_ptr.kib,
            .pids = total.value_ptr.pids.items,
            .processes = total.value_ptr.processes,
            .cpu = total.value_ptr.cpu,
        });
    }
    std.mem.sort(Program, programs.items, {}, Program.moreMemory);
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

test "helpers count towards their parent's program" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var processes: ProcessMap = .empty;
    try processes.put(arena, 1, .{
        .name = "systemd",
        .ppid = 0,
        .exe = null,
        .kib = 5,
    });
    try processes.put(arena, 10, .{
        .name = "firefox",
        .ppid = 1,
        .exe = "/usr/lib/firefox",
        .kib = 100,
    });
    try processes.put(arena, 11, .{
        .name = "Isolated Web Co",
        .ppid = 10,
        .exe = "/usr/lib/firefox",
        .kib = 200,
    });
    try processes.put(arena, 12, .{
        .name = "bash",
        .ppid = 10,
        .exe = "/usr/bin/bash",
        .kib = 20,
    });
    try processes.put(arena, 13, .{
        .name = "foot",
        .ppid = 1,
        .exe = "/usr/bin/foot",
        .kib = 30,
    });

    const top = try groupByProgram(arena, &processes, &.empty, 0);
    try std.testing.expectEqual(4, top.len);
    try std.testing.expectEqualStrings("firefox", top[0].name);
    try std.testing.expectEqual(300, top[0].kib);
    try std.testing.expectEqual(2, top[0].processes);
    try std.testing.expectEqualStrings("foot", top[1].name);
    try std.testing.expectEqual(1, top[1].processes);
    try std.testing.expectEqualStrings("bash", top[2].name);
    try std.testing.expectEqualStrings("systemd", top[3].name);
}

test "only the main processes of closable programs are listed" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var processes: ProcessMap = .empty;
    try processes.put(arena, 10, .{ .name = "firefox", .ppid = 1, .exe = "/firefox", .kib = 400 });
    try processes.put(arena, 11, .{ .name = "Web Content", .ppid = 10, .exe = "/firefox", .kib = 100 });
    // Two separate instances of one program.
    try processes.put(arena, 20, .{ .name = "bash", .ppid = 1, .exe = "/bash", .kib = 200 });
    try processes.put(arena, 21, .{ .name = "bash", .ppid = 1, .exe = "/bash", .kib = 200 });
    // Another user's, and part of the session.
    try processes.put(arena, 30, .{ .name = "dockerd", .ppid = 1, .exe = null, .kib = 300 });
    try processes.put(arena, 40, .{ .name = "Hyprland", .ppid = 1, .exe = "/Hyprland", .kib = 50 });

    const top = try groupByProgram(arena, &processes, &.empty, 0);
    try std.testing.expectEqual(4, top.len);
    try std.testing.expectEqualStrings("firefox", top[0].name);
    try std.testing.expectEqualSlices(u32, &.{10}, top[0].pids);
    // Helpers can't be closed on their own, but are still counted.
    try std.testing.expectEqual(2, top[0].processes);
    try std.testing.expectEqualStrings("bash", top[1].name);
    try std.testing.expectEqual(2, top[1].pids.len);
    try std.testing.expectEqualStrings("dockerd", top[2].name);
    try std.testing.expectEqual(0, top[2].pids.len);
    try std.testing.expectEqualStrings("Hyprland", top[3].name);
    try std.testing.expectEqual(0, top[3].pids.len);
}

test "cpu time is parsed from after the name" {
    // Fields 14, 15 and 22 are utime, stime and starttime.
    const stat = "333005 (cat) R 333003 333003 333003 0 -1 4194304 95 0 0 0 7 3 0 0 20 0 1 0 27929618 6389760 512\n";
    try std.testing.expectEqual(ProcessTime{ .start = 27929618, .ticks = 10 }, parseProcessTime(stat));
    // Names may hold spaces, parentheses and numbers.
    const odd = "42 (a) 1 2 (x) R 1 1 1 0 -1 0 0 0 0 0 5 6 0 0 20 0 1 0 99 0 0\n";
    try std.testing.expectEqual(ProcessTime{ .start = 99, .ticks = 11 }, parseProcessTime(odd));
    // Cut short, or not numbers.
    try std.testing.expectEqual(null, parseProcessTime(""));
    try std.testing.expectEqual(null, parseProcessTime("1 (cat) R 1 1 1 0 -1 0 0 0 0 0 7 3"));
    try std.testing.expectEqual(null, parseProcessTime("1 (cat) R 1 1 1 0 -1 0 0 0 0 0 x 3 0 0 20 0 1 0 5 0"));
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
    try before.put(arena, 10, .{ .name = "firefox", .ppid = 1, .exe = "/firefox", .kib = 1, .time = .{ .start = 5, .ticks = 100 } });
    try before.put(arena, 11, .{ .name = "Web Content", .ppid = 10, .exe = "/firefox", .kib = 1, .time = .{ .start = 6, .ticks = 100 } });
    try before.put(arena, 20, .{ .name = "bash", .ppid = 1, .exe = "/bash", .kib = 1, .time = .{ .start = 7, .ticks = 0 } });

    var now: ProcessMap = .empty;
    try now.put(arena, 10, .{ .name = "firefox", .ppid = 1, .exe = "/firefox", .kib = 1, .time = .{ .start = 5, .ticks = 200 } });
    try now.put(arena, 11, .{ .name = "Web Content", .ppid = 10, .exe = "/firefox", .kib = 1, .time = .{ .start = 6, .ticks = 300 } });
    // Started since: counts as 0 until the next sample.
    try now.put(arena, 12, .{ .name = "Web Content", .ppid = 10, .exe = "/firefox", .kib = 1, .time = .{ .start = 9, .ticks = 50 } });
    // Pid 20 now belongs to another program.
    try now.put(arena, 20, .{ .name = "foot", .ppid = 1, .exe = "/foot", .kib = 2, .time = .{ .start = 8, .ticks = 400 } });

    const top = try groupByProgram(arena, &now, &before, 1000);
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
