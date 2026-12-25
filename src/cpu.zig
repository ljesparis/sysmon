//! CPU use, from /proc/stat.
const std = @import("std");
const Io = std.Io;

const CPU_STATS = "/proc/stat";

pub const CpuTimes = struct {
    total: u64,
    idle: u64,

    /// Fraction of time spent busy since `before`, from 0 to 1.
    pub fn busySince(now: CpuTimes, before: CpuTimes) f64 {
        // iowait can go backwards, hence the saturating subtractions.
        const total = now.total -| before.total;
        if (total == 0) return 0;
        const idle = @min(now.idle -| before.idle, total);
        return @as(f64, @floatFromInt(total - idle)) / @as(f64, @floatFromInt(total));
    }

    pub fn read(io: Io) !CpuTimes {
        var buffer: [4096]u8 = undefined;
        return parse(try Io.Dir.cwd().readFile(
            io,
            CPU_STATS,
            &buffer,
        ));
    }

    /// Parses the aggregate "cpu" line that opens /proc/stat.
    fn parse(stat: []const u8) !CpuTimes {
        const line = stat[0 .. std.mem.findScalar(u8, stat, '\n') orelse stat.len];
        var fields = std.mem.tokenizeScalar(u8, line, ' ');
        if (!std.mem.eql(u8, fields.next() orelse "", "cpu")) return error.InvalidStat;

        // Adds up the first 8 fields, by index:
        //   0 user, 1 nice, 2 system, 3 idle, 4 iowait, 5 irq, 6 softirq, 7 steal
        // All of them count as total time; only idle and iowait as idle time.
        // Fields 8 and 9 (guest, guest_nice) are left out because the kernel
        // already includes them in user and nice.
        var times: CpuTimes = .{ .total = 0, .idle = 0 };
        for (0..8) |i| {
            const ticks = try std.fmt.parseInt(
                u64,
                fields.next() orelse return error.InvalidStat,
                10,
            );
            times.total += ticks;
            // idle (3) and iowait (4): the CPU had nothing to run.
            if (i == 3 or i == 4) times.idle += ticks;
        }
        return times;
    }
};

test "cpu use between two samples" {
    const before = try CpuTimes.parse("cpu  100 0 100 700 100 0 0 0 50 0\ncpu0 1 1 1 1 1 1 1 1 0 0\n");
    const now = try CpuTimes.parse("cpu  120 0 110 760 110 0 0 0 50 0\n");
    try std.testing.expectEqual(1000, before.total);
    try std.testing.expectEqual(800, before.idle);
    try std.testing.expectApproxEqAbs(0.3, now.busySince(before), 1e-9);
    try std.testing.expectEqual(0, now.busySince(now));
}

test "malformed stat is an error" {
    try std.testing.expectError(error.InvalidStat, CpuTimes.parse(""));
    try std.testing.expectError(error.InvalidStat, CpuTimes.parse("cpu  1 2 3\n"));
}
