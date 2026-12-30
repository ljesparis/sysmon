//! User names by uid, from /etc/passwd.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

const PASSWD = "/etc/passwd";

pub const Users = struct {
    names: std.AutoHashMapUnmanaged(u32, []const u8) = .empty,

    /// Read once, at startup: users rarely change while the card is open. An
    /// unreadable file leaves every user unnamed rather than failing.
    pub fn read(allocator: Allocator, io: Io) Allocator.Error!Users {
        const text = Io.Dir.cwd().readFileAlloc(io, PASSWD, allocator, .limited(1 << 20)) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return .{},
        };
        return parse(allocator, text);
    }

    /// Keeps slices of `text`, which must outlive the result.
    fn parse(allocator: Allocator, text: []const u8) Allocator.Error!Users {
        var users: Users = .{};
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| {
            // name:password:uid:...
            var fields = std.mem.splitScalar(u8, line, ':');
            const user = fields.next() orelse continue;
            _ = fields.next() orelse continue;
            const uid = std.fmt.parseInt(u32, fields.next() orelse continue, 10) catch continue;
            if (user.len == 0) continue;
            // The first entry wins, as in getpwuid.
            const entry = try users.names.getOrPut(allocator, uid);
            if (!entry.found_existing) entry.value_ptr.* = user;
        }
        return users;
    }

    /// Its name, or the uid itself for users not in the file (systemd's
    /// dynamic users, for one).
    pub fn name(users: *const Users, arena: Allocator, uid: u32) Allocator.Error![]const u8 {
        return users.names.get(uid) orelse std.fmt.allocPrint(arena, "{d}", .{uid});
    }
};

test "users are named from passwd, or by their uid" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const users = try Users.parse(arena,
        \\root:x:0:0::/root:/bin/bash
        \\luis:x:1000:1000::/home/luis:/bin/zsh
        \\
        \\broken
        \\nouid:x:abc:0::/:/bin/false
        \\other:x:1000:1000::/:/bin/false
    );
    try std.testing.expectEqualStrings("root", try users.name(arena, 0));
    try std.testing.expectEqualStrings("luis", try users.name(arena, 1000));
    try std.testing.expectEqualStrings("61184", try users.name(arena, 61184));
}
