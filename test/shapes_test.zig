const std = @import("std");
const db = @import("database");
const plain = @import("shapes_source");
const made = @import("shapes");

/// Runs a source and its machine with the same failure, and compares what they did.
fn compare(source: anytype, machine: anytype, fail_at: u32, polls: u32) !void {
    var a: db.Ctx = .{ .fail_at = fail_at, .polls = polls };
    var b = a;
    const want: anyerror!u64 = source(&a);
    var frame = machine(&b);
    const got: anyerror!u64 = while (true) if (frame.wait_poll()) |v| break v;
    try std.testing.expectEqualStrings(a.out.items, b.out.items);
    try std.testing.expectEqual(a.closed, b.closed);
    try std.testing.expectEqual(want, got);
}

test "the other shapes do what their source does" {
    for (0..80) |fail| for (0..3) |polls| {
        try compare(plain.shapes, made.shapes, @intCast(fail), @intCast(polls));
        try compare(plain.captures, made.captures, @intCast(fail), @intCast(polls));
        try compare(plain.pointers, made.pointers, @intCast(fail), @intCast(polls));
    };
}

test "a return with no value ends the handler where its source ends" {
    for (0..5) |kind| for (0..8) |fail| {
        var a: db.Ctx = .{ .fail_at = @intCast(fail), .polls = 1 };
        var b = a;
        const want: anyerror!void = plain.returns(&a, @intCast(kind));
        var frame = made.returns(&b, @intCast(kind));
        const got: anyerror!void = while (true) if (frame.wait_poll()) |v| break v;
        try std.testing.expectEqualStrings(a.out.items, b.out.items);
        try std.testing.expectEqual(a.closed, b.closed);
        try std.testing.expectEqual(want, got);
    };
}

/// Runs the handler with a stop at poll `at`, and one more at the next poll when `twice`.
fn stopped(c: *db.Ctx, at: u32, twice: bool) anyerror!u64 {
    var frame = made.shapes(c);
    var i: u32 = 0;
    while (true) : (i += 1) {
        if (i == at or (twice and i == at + 1)) frame.wait_stop();
        if (frame.wait_poll()) |v| return v;
    }
}

test "a stop at each poll, or at two, leaves no work running" {
    for (0..120) |at| for ([_]bool{ false, true }) |twice| {
        var c: db.Ctx = .{ .polls = 1 };
        const got = stopped(&c, @intCast(at), twice);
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

test "a string of many lines keeps its text" {
    for (0..3) |fail| for (0..2) |closed| {
        var a: db.Ctx = .{ .fail_at = @intCast(fail), .closed = @intCast(closed) };
        var b = a;
        const want: anyerror![]const u8 = plain.strings(&a);
        var frame = made.strings(&b);
        const got: anyerror![]const u8 = while (true) if (frame.wait_poll()) |v| break v;
        try std.testing.expectEqualStrings(a.out.items, b.out.items);
        if (want) |text| try std.testing.expectEqualStrings(text, try got) else |err| try std.testing.expectError(err, got);
    };
}
