const std = @import("std");
const Io = std.Io;

const LOADAVG_STATS = "/proc/loadavg";

/// Average number of tasks running, waiting for a CPU or blocked on I/O, over
/// the last 1, 5 and 15 minutes, as in the first three fields of /proc/loadavg.
pub fn read(io: Io) ![3]f64 {
    var buffer: [128]u8 = undefined;
    return parse(try Io.Dir.cwd().readFile(io, LOADAVG_STATS, &buffer));
}

fn parse(loadavg: []const u8) ![3]f64 {
    var fields = std.mem.tokenizeAny(u8, loadavg, " \n");
    var load: [3]f64 = undefined;
    for (&load) |*average| {
        const text = fields.next() orelse return error.InvalidLoadavg;
        average.* = std.fmt.parseFloat(f64, text) catch return error.InvalidLoadavg;
        if (!std.math.isFinite(average.*) or average.* < 0) return error.InvalidLoadavg;
    }
    return load;
}

test "loadavg reads the first three fields" {
    try std.testing.expectEqual([3]f64{ 0.52, 1.5, 12.0 }, try parse("0.52 1.50 12.00 2/1234 56789\n"));
}

test "malformed loadavg is an error" {
    for ([_][]const u8{ "", "0.52 1.50\n", "0.52 x 12.00 2/1234 56789\n", "-1.00 1.50 12.00 2/1234 56789\n", "nan 1.50 12.00 2/1234 56789\n" }) |loadavg| {
        try std.testing.expectError(error.InvalidLoadavg, parse(loadavg));
    }
}
