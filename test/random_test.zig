//! Runs each random handler and its machine from the same start, and compares what they did.
const std = @import("std");
const steps = @import("steps");
const source = @import("random_source");
const made = @import("random");

const seeds_count = 40;
/// Past the last poll of most runs, so that some runs have no stop.
const stops_count = 24;

/// Overwrites the stack that a poll used, so that a pointer into it reads garbage.
noinline fn spoil_stack() void {
    var bytes: [1024]u8 = undefined;
    for (&bytes) |*b| @as(*volatile u8, b).* = 0xEE;
}

fn machine(comptime handler: anytype, c: *steps.Ctx) steps.Failure!u64 {
    var frame = handler(c);
    var is_stopped = false;
    while (true) {
        if (!is_stopped and c.pending >= c.stop_at) {
            frame.wait_stop();
            is_stopped = true;
        }
        if (frame.wait_poll()) |v| return v;
        spoil_stack();
    }
}

fn compare(comptime n: usize, start: steps.Ctx) !void {
    var a = start;
    var b = start;
    const want = source.all[n](&a);
    const got = machine(made.all[n], &b);
    errdefer std.debug.print("handler h{d}, seed {d}, polls {d}, stop {d}\n", .{ n, start.seed, start.polls, start.stop_at });
    try std.testing.expectEqualStrings(a.out.items, b.out.items);
    try std.testing.expectEqual(want, got);
    try std.testing.expectEqual(a.totals, b.totals);
    try std.testing.expectEqual(0, b.running);
}

test "each random handler and its machine do the same, for each failure and each stop" {
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    inline for (0..source.all.len) |n| {
        for (0..seeds_count) |seed| for (0..3) |polls| for (0..stops_count) |stop| {
            _ = arena.reset(.retain_capacity);
            try compare(n, .{ .gpa = arena.allocator(), .seed = seed * 1000, .polls = @intCast(polls), .stop_at = @intCast(stop) });
        };
    }
}
