//! Parsing helpers shared by the /proc readers.
const std = @import("std");

/// The value of a "Key:   value" line.
pub fn field(text: []const u8, key: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line.len > key.len and line[key.len] == ':' and std.mem.startsWith(u8, line, key)) {
            return std.mem.trim(u8, line[key.len + 1 ..], " \t");
        }
    }
    return null;
}

/// The value of a "Key:   123 kB" line.
pub fn kibField(text: []const u8, key: []const u8) ?u64 {
    const value = field(text, key) orelse return null;
    const digits = value[0 .. std.mem.indexOfScalar(u8, value, ' ') orelse value.len];
    return std.fmt.parseInt(u64, digits, 10) catch null;
}

test "fields match the whole key" {
    const rollup = "00400000-7ffc ---p 00000000 00:00 0 [rollup]\nPss_Dirty:  7 kB\nPss:   42 kB\n";
    try std.testing.expectEqual(42, kibField(rollup, "Pss"));
    try std.testing.expectEqual(null, kibField(rollup, "Rss"));
}
