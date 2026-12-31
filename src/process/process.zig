//! Per-program memory and CPU use, from /proc/<pid>.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Users = @import("../users.zig").Users;
const readProcess = @import("read.zig").readProcess;
const parseUptime = @import("read.zig").parseUptime;
const USER_HZ = @import("read.zig").USER_HZ;
const groupByProgram = @import("group.zig").groupByProgram;

const UPTIME = "/proc/uptime";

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

pub const Process = struct {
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
pub const ProcessTime = struct {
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

fn putProcess(arena: Allocator, processes: *ProcessMap, process: Process) !void {
    try processes.put(arena, process.pid, process);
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

test {
    // Each file of the module is tested through this one.
    _ = @import("read.zig");
    _ = @import("group.zig");
}
