const std = @import("std");
const Io = std.Io;
const sysmon = @import("sysmon");

const Cpu = struct {
    /// Busy fraction, 0 to 1.
    total: f64,
    /// Degrees Celsius, null without a known CPU sensor or if it can't be read.
    temp: ?f64,
    /// Load average over 1, 5 and 15 minutes, from /proc/loadavg.
    loadavg: [3]f64,
    /// The same busy fraction for each CPU, in the kernel's order.
    cpus: []const sysmon.CpuUsage,
};

/// One output line. ui/BarWidget.qml reads these fields by name, so renaming
/// one means changing both sides.
const Stats = struct {
    cpu: Cpu,
    /// In KiB. used + cache + free == total; see sysmon.Memory.
    memory: sysmon.Memory,
    /// Largest first by memory.
    programs: []const sysmon.Program,
};

fn printStats(out: *Io.Writer, sample: Stats) !void {
    try std.json.Stringify.value(sample, .{}, out);
    try out.writeByte('\n');
    try out.flush();
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;

    var buffer: [4096]u8 = undefined;
    var stdout: Io.File.Writer = .init(.stdout(), io, &buffer);
    const out = &stdout.interface;

    // One for the current sample and one for the previous, whose CPU times are
    // still needed to compare. They swap roles on every sample.
    var arenas: [2]std.heap.ArenaAllocator = .{ .init(init.gpa), .init(init.gpa) };
    defer for (&arenas) |*arena| arena.deinit();
    var current: usize = 0;

    const sensor = sysmon.TemperatureSensor.find(io);
    // Lives as long as the process, unlike the per-sample arenas.
    var users_arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer users_arena.deinit();
    const users = try sysmon.Users.read(users_arena.allocator(), io);

    // A first reading, so the first sample already has CPU use to show.
    var before = try sysmon.CpuTimes.read(arenas[current].allocator(), io);
    var before_programs = try sysmon.getPrograms(arenas[current].allocator(), io, &users, &.empty, 0);
    try io.sleep(.fromMilliseconds(250), .awake);
    while (true) {
        current = 1 - current;
        _ = arenas[current].reset(.retain_capacity);
        const arena = arenas[current].allocator();

        const now = try sysmon.CpuTimes.read(arena, io);
        const programs = try sysmon.getPrograms(
            arena,
            io,
            &users,
            &before_programs.processes,
            sysmon.getElapsedTicks(now, before),
        );

        printStats(out, .{
            .cpu = .{
                .total = sysmon.getTotalCpuUsage(now, before),
                .temp = if (sensor) |*s| s.read(io) else null,
                .loadavg = try sysmon.readLoadavg(io),
                .cpus = try sysmon.getUsageByCpu(arena, now, before),
            },
            .memory = try sysmon.Memory.read(io),
            .programs = programs.programs,
        }) catch |err| {
            // Whoever was reading has gone, so there is nothing left to do.
            if (stdout.err) |cause| if (cause == error.BrokenPipe) return;
            return err;
        };

        before = now;
        before_programs = programs;
        try io.sleep(.fromSeconds(2), .awake);
    }
}
