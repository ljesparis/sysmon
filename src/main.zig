const std = @import("std");
const Io = std.Io;
const sysmon = @import("sysmon");

/// One output line. ui/BarWidget.qml reads these fields by name, so renaming
/// one means changing both sides.
const Stats = struct {
    /// Busy fraction, 0 to 1.
    cpu: f64,
    /// Memory, in KiB.
    total: u64,
    used: u64,
    /// Largest first.
    top: []const sysmon.Program,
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

    // Holds one sample at a time.
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();

    var before = try sysmon.CpuTimes.read(io);
    try io.sleep(.fromMilliseconds(250), .awake);
    while (true) {
        const now = try sysmon.CpuTimes.read(io);
        const memory = try sysmon.Memory.read(io);
        const top = try sysmon.getTopPrograms(arena.allocator(), io);

        printStats(out, .{
            .cpu = now.busySince(before),
            .total = memory.total,
            .used = memory.used,
            .top = top,
        }) catch |err| {
            // Whoever was reading has gone, so there is nothing left to do.
            if (stdout.err) |cause| if (cause == error.BrokenPipe) return;
            return err;
        };

        before = now;
        _ = arena.reset(.retain_capacity);
        try io.sleep(.fromSeconds(2), .awake);
    }
}
