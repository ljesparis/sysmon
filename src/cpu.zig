//! CPU use, from /proc/stat.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

const CPU_STATS = "/proc/stat";
/// 256 KiB. A cap, not a reservation: a PC with 8 CPUs needs about 3 KiB.
const CPU_STATS_MAX_SIZE = 256 * 1024;

/// Label of the line that adds up every CPU.
const TOTAL = "cpu";

/// Times by label: `TOTAL`, "cpu0", "cpu1"... in the order of /proc/stat.
pub const CpuMap = std.array_hash_map.String(CpuTimes);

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

    /// The keys point into text allocated from `arena`.
    pub fn read(arena: Allocator, io: Io) !CpuMap {
        // Its length depends on the number of CPUs, so no fixed buffer. Streamed
        // because /proc files report a size of 0, which readFileAlloc believes.
        const file = try Io.Dir.cwd().openFile(io, CPU_STATS, .{});
        defer file.close(io);
        var reader = file.readerStreaming(io, &.{});
        const stat = reader.interface.allocRemaining(arena, .limited(CPU_STATS_MAX_SIZE)) catch |err| switch (err) {
            error.ReadFailed => return reader.err.?,
            else => |e| return e,
        };
        return parse(arena, stat);
    }

    /// Parses the "cpu" lines of /proc/stat: the total and one per CPU.
    fn parse(arena: Allocator, stat: []const u8) !CpuMap {
        var it = std.mem.splitScalar(u8, stat, '\n');
        var cpu_times: CpuMap = .empty;
        while (it.next()) |line| {
            var fields = std.mem.tokenizeScalar(u8, line, ' ');
            const cpu_label = fields.next() orelse continue;
            if (!std.mem.startsWith(u8, cpu_label, "cpu")) continue;
            try cpu_times.put(arena, cpu_label, try getTimesByCpu(&fields));
        }
        if (!cpu_times.contains(TOTAL)) return error.InvalidStat;
        return cpu_times;
    }

    fn getTimesByCpu(fields: *std.mem.TokenIterator(u8, .scalar)) !CpuTimes {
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

/// Use of one CPU. ui/BarWidget.qml reads these fields by name, so renaming
/// one means changing both sides.
pub const CpuUsage = struct {
    /// The kernel's label: "cpu0", "cpu1"...
    name: []const u8,
    /// Busy fraction, 0 to 1.
    busy: f64,
};

/// Busy fraction of all the CPUs together since `before`, from 0 to 1.
pub fn getTotalCpuUsage(now: CpuMap, before: CpuMap) f64 {
    // `parse` fails without a total, so every map that was read has one.
    return now.get(TOTAL).?.busySince(before.get(TOTAL).?);
}

/// Ticks of all the CPUs together since `before`, busy or not: what per-process
/// times are a fraction of.
pub fn getElapsedTicks(now: CpuMap, before: CpuMap) u64 {
    return now.get(TOTAL).?.total -| before.get(TOTAL).?.total;
}

/// Compares each CPU with itself in `before`. One that has just come online
/// isn't there, so it is left out until the next sample.
pub fn getUsageByCpu(arena: Allocator, now: CpuMap, before: CpuMap) ![]const CpuUsage {
    var cpus: std.ArrayList(CpuUsage) = .empty;
    var it = now.iterator();
    while (it.next()) |entry| {
        const name = entry.key_ptr.*;
        if (std.mem.eql(u8, name, TOTAL)) continue;
        const previous = before.get(name) orelse continue;
        try cpus.append(arena, .{ .name = name, .busy = entry.value_ptr.busySince(previous) });
    }
    return cpus.items;
}

test "cpu use between two samples" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const before_map = try CpuTimes.parse(arena.allocator(), "cpu  100 0 100 700 100 0 0 0 50 0\n");
    const now_map = try CpuTimes.parse(arena.allocator(), "cpu  120 0 110 760 110 0 0 0 50 0\n");
    const before = before_map.get(TOTAL).?;
    const now = now_map.get(TOTAL).?;
    try std.testing.expectEqual(1000, before.total);
    try std.testing.expectEqual(800, before.idle);
    try std.testing.expectApproxEqAbs(0.3, now.busySince(before), 1e-9);
    try std.testing.expectEqual(0, now.busySince(now));
    try std.testing.expectApproxEqAbs(0.3, getTotalCpuUsage(now_map, before_map), 1e-9);
    try std.testing.expectEqual(100, getElapsedTicks(now_map, before_map));
}

test "use of each cpu, matched by name" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    var before: CpuMap = .empty;
    try before.put(allocator, "cpu", .{ .total = 200, .idle = 200 });
    try before.put(allocator, "cpu0", .{ .total = 100, .idle = 100 });
    try before.put(allocator, "cpu2", .{ .total = 100, .idle = 100 });

    // cpu1 has just come online.
    var now: CpuMap = .empty;
    try now.put(allocator, "cpu", .{ .total = 410, .idle = 310 });
    try now.put(allocator, "cpu0", .{ .total = 200, .idle = 175 });
    try now.put(allocator, "cpu1", .{ .total = 10, .idle = 10 });
    try now.put(allocator, "cpu2", .{ .total = 200, .idle = 125 });

    const cpus = try getUsageByCpu(allocator, now, before);
    try std.testing.expectEqual(2, cpus.len);
    try std.testing.expectEqualStrings("cpu0", cpus[0].name);
    try std.testing.expectApproxEqAbs(0.25, cpus[0].busy, 1e-9);
    try std.testing.expectEqualStrings("cpu2", cpus[1].name);
    try std.testing.expectApproxEqAbs(0.75, cpus[1].busy, 1e-9);
}

test "malformed stat is an error" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    for ([_][]const u8{ "", "cpu  1 2 3\n", "cpu0 1 1 1 1 1 1 1 1 0 0\n" }) |stat| {
        try std.testing.expectError(error.InvalidStat, CpuTimes.parse(arena.allocator(), stat));
    }
}

test "a field that is not a number is an error" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectError(
        error.InvalidCharacter,
        CpuTimes.parse(arena.allocator(), "cpu  1 2 x 4 5 6 7 8 0 0\n"),
    );
}

test "parse a full /proc/stat" {
    const stat =
        \\cpu  461704 281 151655 22393938 8166 52037 19214 0 0 0
        \\cpu0 58756 29 20008 2792208 1095 6061 4187 0 0 0
        \\cpu1 58537 23 19762 2792925 1009 6004 3849 0 0 0
        \\cpu2 57450 29 19268 2794492 1101 6089 3062 0 0 0
        \\cpu3 58645 45 19118 2799169 1148 5415 1942 0 0 0
        \\cpu4 56769 33 17824 2806026 952 5226 1642 0 0 0
        \\cpu5 57945 49 18170 2806649 1115 5128 1553 0 0 0
        \\cpu6 55270 29 19038 2799269 847 13019 1491 0 0 0
        \\cpu7 58330 40 18462 2803198 895 5092 1483 0 0 0
        \\intr 100928648 144 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 19 1 1 1 0 0 0 0 0 0 0 0 0 1 156 0 0 216419 0 0 0 0 0 0 0 0 0 17925 0 0 0 0 0 0 0 0 439985 0 0 0 0 0 0 0 0 0 0 3855124 350702 0 1391 1244 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
        \\ctxt 129325034
        \\btime 1798283237
        \\processes 162018
        \\procs_running 1
        \\procs_blocked 0
        \\softirq 41631857 457633 3145889 3598 798828 215273 0 29248 19346772 3 17634613
        \\
    ;
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const times = try CpuTimes.parse(arena.allocator(), stat);

    // "cpu" is the aggregate of all of them.
    const expected = [_]struct { []const u8, CpuTimes }{
        .{ "cpu", .{ .total = 23086995, .idle = 22402104 } },
        .{ "cpu0", .{ .total = 2882344, .idle = 2793303 } },
        .{ "cpu1", .{ .total = 2882109, .idle = 2793934 } },
        .{ "cpu2", .{ .total = 2881491, .idle = 2795593 } },
        .{ "cpu3", .{ .total = 2885482, .idle = 2800317 } },
        .{ "cpu4", .{ .total = 2888472, .idle = 2806978 } },
        .{ "cpu5", .{ .total = 2890609, .idle = 2807764 } },
        .{ "cpu6", .{ .total = 2888963, .idle = 2800116 } },
        .{ "cpu7", .{ .total = 2887500, .idle = 2804093 } },
    };
    try std.testing.expectEqual(expected.len, times.count());
    for (expected) |entry| {
        const name, const cpu_times = entry;
        try std.testing.expectEqual(cpu_times, times.get(name));
    }
}
