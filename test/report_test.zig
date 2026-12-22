const std = @import("std");
const db = @import("database");
const plain = @import("report_source");
const made = @import("report");

fn drive(frame: anytype, stop_at: ?u32) @TypeOf(frame.*).WaitResult {
    var polls: u32 = 0;
    while (true) : (polls += 1) {
        if (stop_at == polls) frame.wait_stop();
        if (frame.wait_poll()) |v| return v;
    }
}

test "a generated handler does what its source does, for each operation that fails" {
    for (0..2) |active| for (0..8) |limit| for (0..14) |fail| for (0..3) |polls| {
        var a: db.Ctx = .{ .fail_at = @intCast(fail), .polls = @intCast(polls), .is_active = active == 1 };
        var b = a;
        const want = plain.report(&a, 4, @intCast(limit));
        var frame = made.report(&b, 4, @intCast(limit));
        const got = drive(&frame, null);
        try std.testing.expectEqualStrings(a.out.items, b.out.items);
        try std.testing.expectEqual(a.closed, b.closed);
        try std.testing.expectEqualDeep(@as(anyerror!plain.Reply, want), if (got) |v| @as(anyerror!plain.Reply, .{ .total = v.total, .names = v.names }) else |e| e);
    };
}

test "a stop at each poll ends the handler, after its cleanup" {
    for (0..14) |at| {
        var c: db.Ctx = .{ .polls = 2 };
        var frame = made.report(&c, 4, 1);
        const got = drive(&frame, @intCast(at));
        try std.testing.expectEqual(0, c.running);
        const began = std.mem.indexOf(u8, c.out.items, "begin;") != null;
        try std.testing.expectEqual(@intFromBool(began and !std.mem.endsWith(u8, c.out.items, "stop begin;")), c.closed);
        if (at < 9) try std.testing.expectError(error.Stopped, got);
        const commits = std.mem.indexOf(u8, c.out.items, "commit") != null;
        if (c.closed == 1 and !commits) try std.testing.expect(std.mem.indexOf(u8, c.out.items, "rollback") != null);
    }
}
