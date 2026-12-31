//! Groups processes into programs: memory and pids per program, largest first.
const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Process = @import("../process.zig").Process;
const Program = @import("../process.zig").Program;
const ProcessMap = @import("../process.zig").ProcessMap;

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

fn moreMemory(comptime T: type) fn (void, T, T) bool {
    comptime assert(@hasField(T, "kib"));
    return struct {
        fn compare(_: void, a: T, b: T) bool {
            return a.kib > b.kib;
        }
    }.compare;
}

pub fn groupByProgram(
    arena: Allocator,
    processes: *const ProcessMap,
) Allocator.Error![]Program {
    const Total = struct {
        kib: u64 = 0,
        pids: std.ArrayList(u32) = .empty,
        details: std.ArrayList(Process) = .empty,
    };
    var totals: std.StringHashMapUnmanaged(Total) = .empty;
    var all = processes.iterator();
    // Group processes by program: add up their memory, and collect the pids
    // that close it. Only main processes are collected, as helpers go with
    // them.
    while (all.next()) |entry| {
        const process = entry.value_ptr.*;
        const name = programName(processes, process);
        const total = try totals.getOrPutValue(arena, name, .{});
        total.value_ptr.kib += process.kib;
        try total.value_ptr.details.append(arena, process);

        // Without an exe it is another user's process, which we can't signal.
        if (process.exe != null and !isSessionProgram(name) and
            sameProgramParent(processes, process) == null)
        {
            try total.value_ptr.pids.append(arena, process.pid);
        }
    }

    var programs: std.ArrayList(Program) = .empty;
    var it = totals.iterator();
    // Turn the map into a list, since a map can't be sorted.
    while (it.next()) |total| {
        const details = total.value_ptr.details.items;
        std.mem.sort(Process, details, {}, moreMemory(Process));
        try programs.append(arena, .{
            .name = total.key_ptr.*,
            .kib = total.value_ptr.kib,
            .pids = total.value_ptr.pids.items,
            .details = details,
        });
    }
    std.mem.sort(Program, programs.items, {}, moreMemory(Program));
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
    // Names must match exactly, uncut as `getFullProgramName` returns them.
    for (SESSION_PROGRAMS) |program| {
        if (std.mem.eql(u8, name, program)) return true;
    }
    return false;
}

fn putProcess(arena: Allocator, processes: *ProcessMap, process: Process) !void {
    try processes.put(arena, process.pid, process);
}

test "helpers count towards their parent's program" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var processes: ProcessMap = .empty;
    try putProcess(arena, &processes, .{
        .pid = 1,
        .name = "systemd",
        .ppid = 0,
        .exe = null,
        .kib = 5,
    });
    try putProcess(arena, &processes, .{
        .pid = 10,
        .name = "firefox",
        .ppid = 1,
        .exe = "/usr/lib/firefox",
        .kib = 100,
    });
    try putProcess(arena, &processes, .{
        .pid = 11,
        .name = "Isolated Web Co",
        .ppid = 10,
        .exe = "/usr/lib/firefox",
        .kib = 200,
    });
    try putProcess(arena, &processes, .{
        .pid = 12,
        .name = "bash",
        .ppid = 10,
        .exe = "/usr/bin/bash",
        .kib = 20,
    });
    try putProcess(arena, &processes, .{
        .pid = 13,
        .name = "foot",
        .ppid = 1,
        .exe = "/usr/bin/foot",
        .kib = 30,
    });

    const top = try groupByProgram(arena, &processes);
    try std.testing.expectEqual(4, top.len);
    try std.testing.expectEqualStrings("firefox", top[0].name);
    try std.testing.expectEqual(300, top[0].kib);
    try std.testing.expectEqual(2, top[0].details.len);
    try std.testing.expectEqualStrings("foot", top[1].name);
    try std.testing.expectEqual(1, top[1].details.len);
    try std.testing.expectEqualStrings("bash", top[2].name);
    try std.testing.expectEqualStrings("systemd", top[3].name);
}

test "only the main processes of closable programs are listed" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var processes: ProcessMap = .empty;
    try putProcess(arena, &processes, .{ .pid = 10, .name = "firefox", .ppid = 1, .exe = "/firefox", .kib = 400 });
    try putProcess(arena, &processes, .{ .pid = 11, .name = "Web Content", .ppid = 10, .exe = "/firefox", .kib = 100 });
    // Two separate instances of one program.
    try putProcess(arena, &processes, .{ .pid = 20, .name = "bash", .ppid = 1, .exe = "/bash", .kib = 200 });
    try putProcess(arena, &processes, .{ .pid = 21, .name = "bash", .ppid = 1, .exe = "/bash", .kib = 200 });
    // Another user's, and part of the session.
    try putProcess(arena, &processes, .{ .pid = 30, .name = "dockerd", .ppid = 1, .exe = null, .kib = 300 });
    try putProcess(arena, &processes, .{ .pid = 40, .name = "Hyprland", .ppid = 1, .exe = "/Hyprland", .kib = 50 });

    const top = try groupByProgram(arena, &processes);
    try std.testing.expectEqual(4, top.len);
    try std.testing.expectEqualStrings("firefox", top[0].name);
    try std.testing.expectEqualSlices(u32, &.{10}, top[0].pids);
    // Helpers can't be closed on their own, but are still counted.
    try std.testing.expectEqual(2, top[0].details.len);
    try std.testing.expectEqualStrings("bash", top[1].name);
    try std.testing.expectEqual(2, top[1].pids.len);
    try std.testing.expectEqualStrings("dockerd", top[2].name);
    try std.testing.expectEqual(0, top[2].pids.len);
    try std.testing.expectEqualStrings("Hyprland", top[3].name);
    try std.testing.expectEqual(0, top[3].pids.len);
}

test "a program lists each of its processes, largest first" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var processes: ProcessMap = .empty;
    try putProcess(arena, &processes, .{ .pid = 10, .name = "firefox", .ppid = 1, .exe = "/firefox", .kib = 100, .user = "luis", .state = 'S', .command = "/firefox", .age = 60 });
    try putProcess(arena, &processes, .{ .pid = 11, .name = "Web Content", .ppid = 10, .exe = "/firefox", .kib = 300, .user = "luis", .state = 'R', .command = "/firefox -contentproc", .age = 30 });
    try putProcess(arena, &processes, .{ .pid = 20, .name = "bash", .ppid = 1, .exe = "/bash", .kib = 50 });

    const top = try groupByProgram(arena, &processes);
    try std.testing.expectEqualStrings("firefox", top[0].name);
    try std.testing.expectEqual(2, top[0].details.len);
    const first = top[0].details[0];
    try std.testing.expectEqual(11, first.pid);
    try std.testing.expectEqualStrings("luis", first.user);
    try std.testing.expectEqual('R', first.state);
    try std.testing.expectEqualStrings("/firefox -contentproc", first.command);
    try std.testing.expectEqual(30, first.age);
    try std.testing.expectEqual(300, first.kib);
    try std.testing.expectEqual(10, top[0].details[1].pid);
    try std.testing.expectEqual(1, top[1].details.len);
}
