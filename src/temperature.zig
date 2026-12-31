//! CPU temperature, from /sys/class/hwmon.
const std = @import("std");
const Io = std.Io;

const HWMON = "/sys/class/hwmon";

/// Drivers that measure the CPU, each with the labels of the input for the
/// whole chip, best first. k10temp's Tctl can carry an offset that Tdie,
/// where there is one, doesn't.
const SENSORS = [_]struct { driver: []const u8, labels: []const []const u8 }{
    .{ .driver = "k10temp", .labels = &.{ "Tdie", "Tctl" } },
    .{ .driver = "coretemp", .labels = &.{"Package id 0"} },
};

/// The CPU's temperature input. hwmon numbering changes between boots, so it
/// is looked up by driver name, once.
pub const Sensor = struct {
    /// Like "/sys/class/hwmon/hwmon2/temp1_input".
    buffer: [64]u8,
    len: usize,
    /// From getLabelRank, lower is better.
    rank: usize,

    /// Null without a known CPU sensor (VMs, other hardware): no other sensor
    /// is taken in its place.
    pub fn find(io: Io) ?Sensor {
        var hwmon = Io.Dir.cwd().openDir(
            io,
            HWMON,
            .{ .iterate = true },
        ) catch return null;
        defer hwmon.close(io);

        var best: ?Sensor = null;
        var devices = hwmon.iterate();
        while (devices.next(io) catch return best) |device| {
            best = getBetter(best, findInDevice(io, hwmon, device.name));
        }
        return best;
    }

    /// The best sensor of one device, like "hwmon2". Null if it isn't the
    /// CPU's or can't be read.
    fn findInDevice(io: Io, hwmon: Io.Dir, device: []const u8) ?Sensor {
        var dir = hwmon.openDir(
            io,
            device,
            .{ .iterate = true },
        ) catch return null;
        defer dir.close(io);

        var name_buffer: [32]u8 = undefined;
        const driver = std.mem.trim(
            u8,
            dir.readFile(io, "name", &name_buffer) catch return null,
            " \n",
        );

        var best: ?Sensor = null;
        var files = dir.iterate();
        while (files.next(io) catch null) |file| {
            best = getBetter(best, fromFile(io, dir, device, driver, file.name));
        }
        return best;
    }

    /// The sensor that a device's file labels. Null if it isn't a label file,
    /// can't be read or isn't for the whole CPU.
    fn fromFile(
        io: Io,
        dir: Io.Dir,
        device: []const u8,
        driver: []const u8,
        file_name: []const u8,
    ) ?Sensor {
        const input = getInputPrefix(file_name) orelse return null;
        var label_buffer: [32]u8 = undefined;
        const label = std.mem.trim(
            u8,
            dir.readFile(io, file_name, &label_buffer) catch return null,
            " \n",
        );

        var sensor: Sensor = undefined;
        sensor.rank = getLabelRank(driver, label) orelse return null;
        const path = std.fmt.bufPrint(
            &sensor.buffer,
            HWMON ++ "/{s}/{s}_input",
            .{ device, input },
        ) catch return null;
        sensor.len = path.len;
        return sensor;
    }

    /// The one with the lower rank; on a tie, the one found first.
    fn getBetter(best: ?Sensor, candidate: ?Sensor) ?Sensor {
        const current = best orelse return candidate;
        const new = candidate orelse return best;
        return if (new.rank < current.rank) new else best;
    }

    /// In degrees Celsius. Null if the reading fails: the sample goes on
    /// without it.
    pub fn read(sensor: *const Sensor, io: Io) ?f64 {
        var buffer: [16]u8 = undefined;
        return parseMillidegrees(Io.Dir.cwd().readFile(
            io,
            sensor.buffer[0..sensor.len],
            &buffer,
        ) catch return null) catch null;
    }
};

/// "temp1" for "temp1_label"; null for any other file.
fn getInputPrefix(file_name: []const u8) ?[]const u8 {
    const suffix = "_label";
    if (!std.mem.startsWith(
        u8,
        file_name,
        "temp",
    ) or !std.mem.endsWith(
        u8,
        file_name,
        suffix,
    )) return null;
    return file_name[0 .. file_name.len - suffix.len];
}

/// Position of `label` among the preferred labels for `driver`, lower is
/// better. Null if the driver isn't a CPU sensor or the input isn't the
/// whole chip.
fn getLabelRank(driver: []const u8, label: []const u8) ?usize {
    for (SENSORS) |sensor| {
        if (!std.mem.eql(u8, driver, sensor.driver)) continue;
        for (sensor.labels, 0..) |wanted, i| {
            if (std.mem.eql(u8, label, wanted)) return i;
        }
    }
    return null;
}

/// A temp*_input value, in millidegrees, as degrees Celsius.
fn parseMillidegrees(text: []const u8) !f64 {
    const millidegrees = try std.fmt.parseInt(i64, std.mem.trim(u8, text, " \n"), 10);
    return @as(f64, @floatFromInt(millidegrees)) / 1000;
}

test "only label files name an input" {
    try std.testing.expectEqualStrings("temp1", getInputPrefix("temp1_label").?);
    try std.testing.expectEqualStrings("temp10", getInputPrefix("temp10_label").?);
    for ([_][]const u8{ "temp1_input", "name", "in0_label", "fan1_label", "temp1_label_" }) |name| {
        try std.testing.expectEqual(null, getInputPrefix(name));
    }
}

test "cpu sensors by driver and label" {
    try std.testing.expectEqual(0, getLabelRank("k10temp", "Tdie"));
    try std.testing.expectEqual(1, getLabelRank("k10temp", "Tctl"));
    try std.testing.expectEqual(0, getLabelRank("coretemp", "Package id 0"));

    // A core, another socket, or a sensor that isn't the CPU's.
    try std.testing.expectEqual(null, getLabelRank("k10temp", "Tccd1"));
    try std.testing.expectEqual(null, getLabelRank("coretemp", "Core 0"));
    try std.testing.expectEqual(null, getLabelRank("coretemp", "Package id 1"));
    try std.testing.expectEqual(null, getLabelRank("amdgpu", "edge"));
    try std.testing.expectEqual(null, getLabelRank("acpitz", "Tctl"));
    try std.testing.expectEqual(null, getLabelRank("nvme", "Composite"));
}

test "the lower rank wins, and the first one on a tie" {
    const tctl: Sensor = .{ .buffer = undefined, .len = 1, .rank = 1 };
    const tdie: Sensor = .{ .buffer = undefined, .len = 2, .rank = 0 };
    const other_tdie: Sensor = .{ .buffer = undefined, .len = 3, .rank = 0 };

    try std.testing.expectEqual(null, Sensor.getBetter(null, null));
    try std.testing.expectEqual(1, Sensor.getBetter(null, tctl).?.len);
    try std.testing.expectEqual(1, Sensor.getBetter(tctl, null).?.len);
    try std.testing.expectEqual(2, Sensor.getBetter(tctl, tdie).?.len);
    try std.testing.expectEqual(2, Sensor.getBetter(tdie, tctl).?.len);
    try std.testing.expectEqual(2, Sensor.getBetter(tdie, other_tdie).?.len);
}

test "temperatures come in millidegrees" {
    try std.testing.expectEqual(52.375, try parseMillidegrees("52375\n"));
    try std.testing.expectEqual(-5, try parseMillidegrees("-5000"));
    try std.testing.expectError(error.InvalidCharacter, parseMillidegrees("hot\n"));
    try std.testing.expectError(error.InvalidCharacter, parseMillidegrees(""));
}
