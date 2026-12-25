//! Per-program memory use, from /proc/<pid>.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const utils = @import("utils.zig");

pub const TOP_COUNT = 10;

pub const Program = struct {
    name: []const u8,
    kib: u64,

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
};

const ProcessMap = std.AutoHashMapUnmanaged(u32, Process);

/// The programs using the most memory, largest first. Allocates freely from
/// `arena`, which the caller is expected to reset.
pub fn getTopPrograms(arena: Allocator, io: Io) ![]const Program {
    var proc = try Io.Dir.cwd().openDir(io, "/proc", .{ .iterate = true });
    defer proc.close(io);

    var processes: ProcessMap = .empty;
    var entries = proc.iterate();
    while (try entries.next(io)) |entry| {
        const pid = std.fmt.parseInt(u32, entry.name, 10) catch continue;
        const process = try readProcess(arena, io, proc, pid) orelse continue;
        try processes.put(arena, pid, process);
    }
    return rank(arena, &processes);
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

    var exe_buffer: [Io.Dir.max_path_bytes]u8 = undefined;
    const exe: ?[]const u8 = if (proc.readLink(io, procPath(
        &path_buffer,
        pid,
        "exe",
    ), &exe_buffer)) |len|
        try arena.dupe(u8, exe_buffer[0..len])
    else |_|
        null;

    return .{
        .name = try printableName(arena, name),
        .ppid = ppid,
        .exe = exe,
        .kib = kib,
    };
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

/// Process names are arbitrary bytes, but JSON strings must be UTF-8.
fn printableName(
    arena: Allocator,
    name: []const u8,
) Allocator.Error![]const u8 {
    const copy = try arena.dupe(u8, name);
    if (!std.unicode.utf8ValidateSlice(copy)) {
        for (copy) |*byte| {
            if (byte.* >= 0x80) byte.* = '?';
        }
    }
    return copy;
}

fn rank(
    arena: Allocator,
    processes: *const ProcessMap,
) Allocator.Error![]const Program {
    var totals: std.StringHashMapUnmanaged(u64) = .empty;
    var all = processes.valueIterator();
    while (all.next()) |process| {
        const total = try totals.getOrPutValue(arena, programName(processes, process.*), 0);
        total.value_ptr.* += process.kib;
    }

    var programs: std.ArrayList(Program) = .empty;
    var it = totals.iterator();
    while (it.next()) |total| {
        try programs.append(arena, .{ .name = total.key_ptr.*, .kib = total.value_ptr.* });
    }
    std.mem.sort(Program, programs.items, {}, Program.moreMemory);
    return programs.items[0..@min(TOP_COUNT, programs.items.len)];
}

/// Helpers running their parent's binary count as the parent's program
/// (Firefox names its children "Isolated Web Co" and the like).
fn programName(
    processes: *const ProcessMap,
    process: Process,
) []const u8 {
    var current = process;
    // Bounded because /proc isn't read atomically: reused pids could form a loop.
    for (0..64) |_| {
        const exe = current.exe orelse break;
        const parent = processes.get(current.ppid) orelse break;
        if (!std.mem.eql(u8, exe, parent.exe orelse break)) break;
        current = parent;
    }
    return current.name;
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

    const top = try rank(arena, &processes);
    try std.testing.expectEqual(4, top.len);
    try std.testing.expectEqualStrings("firefox", top[0].name);
    try std.testing.expectEqual(300, top[0].kib);
    try std.testing.expectEqualStrings("foot", top[1].name);
    try std.testing.expectEqualStrings("bash", top[2].name);
    try std.testing.expectEqualStrings("systemd", top[3].name);
}

test "names that are not UTF-8 are made printable" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try std.testing.expectEqualStrings("a?b", try printableName(arena, "a\xffb"));
    try std.testing.expectEqualStrings("ñandú", try printableName(arena, "ñandú"));
}
