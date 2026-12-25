const std = @import("std");
const Io = std.Io;
const utils = @import("utils.zig");

const MEMORY_STATS = "/proc/meminfo";

/// System memory, in KiB.
pub const Memory = struct {
    total: u64,
    used: u64,

    pub fn read(io: Io) !Memory {
        var buffer: [8192]u8 = undefined;
        return parse(try Io.Dir.cwd().readFile(
            io,
            MEMORY_STATS,
            &buffer,
        ));
    }

    fn parse(meminfo: []const u8) !Memory {
        const total = utils.kibField(meminfo, "MemTotal") orelse return error.InvalidMeminfo;
        const available = utils.kibField(meminfo, "MemAvailable") orelse return error.InvalidMeminfo;
        return .{ .total = total, .used = total -| available };
    }
};

test "used memory excludes what is available" {
    const memory = try Memory.parse("MemTotal:  8000 kB\nMemFree:  100 kB\nMemAvailable:  5000 kB\n");
    try std.testing.expectEqual(Memory{ .total = 8000, .used = 3000 }, memory);
}
