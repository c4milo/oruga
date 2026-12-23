const std = @import("std");
const db = @import("database");
const plain = @import("order_source");
const made = @import("order");

/// Overwrites the stack that a poll used, so that a pointer into it reads garbage.
noinline fn spoil_stack() void {
    var bytes: [8192]u8 = undefined;
    for (&bytes) |*b| @as(*volatile u8, b).* = 0xEE;
}

fn run(frame: anytype) @TypeOf(frame.*).WaitResult {
    while (true) {
        if (frame.wait_poll()) |v| return v;
        spoil_stack();
    }
}

/// Runs a source and its machine with each failure, and with no failure.
fn compare(comptime name: []const u8, args: anytype) !void {
    for (0..14) |fail| for (0..3) |polls| {
        var a: db.Ctx = .{ .fail_at = @intCast(fail), .polls = @intCast(polls) };
        var b = a;
        errdefer std.debug.print("{s} {any}: fail {d}, polls {d}\n", .{ name, args, fail, polls });
        const want: anyerror!u64 = @call(.auto, @field(plain, name), .{&a} ++ args);
        var frame = @call(.auto, @field(made, name), .{&b} ++ args);
        const got: anyerror!u64 = run(&frame);
        try std.testing.expectEqualStrings(a.out.items, b.out.items);
        try std.testing.expectEqual(want, got);
        try std.testing.expectEqual(0, b.running);
    };
}

test "what runs before a wait and after it keeps its order" {
    try compare("operators", .{});
    try compare("arguments", .{});
    try compare("nested", .{});
    try compare("failures", .{});
    try compare("structs", .{});
    try compare("places", .{});
}

test "a value that a pointer names lives across each wait" {
    for (0..3) |n| try compare("pointers", .{@as(u64, n)});
}

test "a choice, a block and a loop that wait give the value of their source" {
    for (0..6) |kind| {
        try compare("choices", .{@as(u32, @intCast(kind))});
        try compare("blocks", .{@as(u32, @intCast(kind))});
        try compare("loops", .{@as(u32, @intCast(kind))});
        try compare("outer_loops", .{@as(u32, @intCast(kind))});
    }
    for (0..3) |kind| {
        try compare("each_case_returns", .{@as(u32, @intCast(kind))});
        try compare("endless", .{@as(u32, @intCast(kind * 7))});
    }
    for (0..3) |kind| try compare("ends", .{@as(u32, @intCast(kind))});
}
