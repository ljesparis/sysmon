const std = @import("std");
const Io = std.Io;
const utils = @import("utils.zig");

const MEMORY_STATS = "/proc/meminfo";

/// System memory, in KiB. `used + cache + free == total`, every segment taken
/// from /proc/meminfo fields, the same way htop splits its bar:
///
/// - `free`: `MemFree`, memory holding nothing.
/// - `cache`: `Buffers + Cached + SReclaimable - Shmem`, page and slab cache the
///   kernel can hand back. `Shmem` (tmpfs, shared memory) sits inside `Cached`
///   but can't be dropped, so it is taken out and counts as used.
/// - `used`: everything else.
///
/// `MemAvailable` is not used: it is the kernel's estimate of what could be
/// freed, not a sum of fields, so it can't be split into segments.
pub const Memory = struct {
    total: u64,
    used: u64,
    cache: u64,
    free: u64,

    pub fn read(io: Io) !Memory {
        var buffer: [8192]u8 = undefined;
        return parse(try Io.Dir.cwd().readFile(
            io,
            MEMORY_STATS,
            &buffer,
        ));
    }

    fn parse(meminfo: []const u8) !Memory {
        const total = try kib(meminfo, "MemTotal");
        const free = @min(try kib(meminfo, "MemFree"), total);
        const reclaimable = (try kib(meminfo, "Buffers")) +| (try kib(meminfo, "Cached")) +|
            (try kib(meminfo, "SReclaimable"));
        const cache = @min(reclaimable -| try kib(meminfo, "Shmem"), total - free);
        return .{ .total = total, .used = total - free - cache, .cache = cache, .free = free };
    }

    fn kib(meminfo: []const u8, key: []const u8) !u64 {
        return utils.kibField(meminfo, key) orelse error.InvalidMeminfo;
    }
};

test "memory splits into used, cache and free" {
    const memory = try Memory.parse(
        \\MemTotal:     8000 kB
        \\MemFree:      1000 kB
        \\MemAvailable: 5000 kB
        \\Buffers:       100 kB
        \\Cached:       3000 kB
        \\Shmem:         400 kB
        \\SReclaimable:  300 kB
        \\
    );
    try std.testing.expectEqual(Memory{ .total = 8000, .used = 4000, .cache = 3000, .free = 1000 }, memory);
}

test "shared memory larger than the cache leaves no cache" {
    const memory = try Memory.parse("MemTotal: 8000 kB\nMemFree: 1000 kB\nBuffers: 0 kB\nCached: 200 kB\nShmem: 500 kB\nSReclaimable: 100 kB\n");
    try std.testing.expectEqual(Memory{ .total = 8000, .used = 7000, .cache = 0, .free = 1000 }, memory);
}

test "segments never exceed the total" {
    const memory = try Memory.parse("MemTotal: 8000 kB\nMemFree: 5000 kB\nBuffers: 0 kB\nCached: 6000 kB\nShmem: 0 kB\nSReclaimable: 0 kB\n");
    try std.testing.expectEqual(Memory{ .total = 8000, .used = 0, .cache = 3000, .free = 5000 }, memory);

    const overfree = try Memory.parse("MemTotal: 8000 kB\nMemFree: 9000 kB\nBuffers: 0 kB\nCached: 100 kB\nShmem: 0 kB\nSReclaimable: 0 kB\n");
    try std.testing.expectEqual(Memory{ .total = 8000, .used = 0, .cache = 0, .free = 8000 }, overfree);
}

test "malformed meminfo is an error" {
    const complete = "MemTotal: 8000 kB\nMemFree: 1000 kB\nBuffers: 0 kB\nCached: 200 kB\nShmem: 0 kB\nSReclaimable: 0 kB\n";
    _ = try Memory.parse(complete);
    for ([_][]const u8{
        "",
        "MemFree: 1000 kB\nBuffers: 0 kB\nCached: 200 kB\nShmem: 0 kB\nSReclaimable: 0 kB\n",
        "MemTotal: 8000 kB\nBuffers: 0 kB\nCached: 200 kB\nShmem: 0 kB\nSReclaimable: 0 kB\n",
        "MemTotal: 8000 kB\nMemFree: 1000 kB\nBuffers: 0 kB\nCached: 200 kB\nShmem: 0 kB\n",
        "MemTotal: 8000 kB\nMemFree: 1000 kB\nBuffers: 0 kB\nCached: 200 kB\nSReclaimable: 0 kB\n",
        "MemTotal: x kB\nMemFree: 1000 kB\nBuffers: 0 kB\nCached: 200 kB\nShmem: 0 kB\nSReclaimable: 0 kB\n",
        "MemTotal: 8000 kB\nMemFree:\nBuffers: 0 kB\nCached: 200 kB\nShmem: 0 kB\nSReclaimable: 0 kB\n",
    }) |meminfo| {
        try std.testing.expectError(error.InvalidMeminfo, Memory.parse(meminfo));
    }
}
