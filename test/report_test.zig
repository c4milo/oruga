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

/// Runs the source and the machine from the same start, and compares what they did.
fn compare(start: db.Ctx, limit: u32) !void {
    var a = start;
    var b = start;
    const want: anyerror!plain.Reply = plain.report(&a, 4, limit);
    var frame = made.report(&b, 4, limit);
    const got: anyerror!plain.Reply = if (drive(&frame, null)) |v| .{ .total = v.total, .names = v.names } else |e| e;
    try std.testing.expectEqualStrings(a.out.items, b.out.items);
    try std.testing.expectEqual(a.closed, b.closed);
    try std.testing.expectEqualDeep(want, got);
}

test "a generated handler does what its source does, for each operation that fails" {
    for ([_]bool{ false, true }) |active| for (0..8) |limit| for (0..14) |fail| for (0..3) |polls|
        try compare(.{ .fail_at = @intCast(fail), .polls = @intCast(polls), .is_active = active }, @intCast(limit));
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
