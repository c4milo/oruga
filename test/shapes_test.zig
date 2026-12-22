const std = @import("std");
const db = @import("database");
const plain = @import("shapes_source");
const made = @import("shapes");

test "the other shapes do what their source does" {
    for (0..24) |fail| for (0..3) |polls| {
        var a: db.Ctx = .{ .fail_at = @intCast(fail), .polls = @intCast(polls) };
        var b = a;
        const want: anyerror!u64 = plain.shapes(&a);
        var frame = made.shapes(&b);
        const got = while (true) if (frame.wait_poll()) |v| break v;
        try std.testing.expectEqualStrings(a.out.items, b.out.items);
        try std.testing.expectEqual(a.closed, b.closed);
        try std.testing.expectEqual(want, got);
    };
}

test "a stop at each poll, or at two, leaves no work running" {
    for (0..40) |at| for (0..2) |twice| {
        var c: db.Ctx = .{ .polls = 1 };
        var frame = made.shapes(&c);
        var i: u32 = 0;
        const got = while (true) : (i += 1) {
            if (i == at or (twice == 1 and i == at + 1)) frame.wait_stop();
            if (frame.wait_poll()) |v| break v;
        };
        try std.testing.expectEqual(0, c.running);
        if (at == 0) try std.testing.expectError(error.Stopped, got);
    };
}

test "a handler that never returns ends at a stop" {
    var c: db.Ctx = .{};
    var frame = made.forever(&c);
    for (0..100) |_| try std.testing.expectEqual(null, frame.wait_poll());
    frame.wait_stop();
    try std.testing.expectError(error.Stopped, frame.wait_poll().?);
    var other = made.no_value(&c);
    _ = other.wait_poll();
    try other.wait_poll().?;
}
