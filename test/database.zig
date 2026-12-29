//! A database that answers after some polls, and a log of all it was asked.
const std = @import("std");

pub const Row = struct { amount: u64 };
pub const User = struct { id: u32, active: bool };
pub const Failure = error{ Down, Gone };

pub const Ctx = struct {
    out: std.ArrayList(u8) = .empty,
    /// The number of the operation that fails, and the polls each one takes.
    fail_at: u32 = 0,
    polls: u32 = 1,
    ops: u32 = 0,
    closed: u32 = 0,
    running: u32 = 0,
    rows: [4]Row = undefined,
    is_active: bool = true,

    pub fn log(c: *Ctx, what: anytype) void {
        c.print("log {any};", .{what});
    }
    /// A method that takes a list, as `sum` does.
    pub fn sum(c: *Ctx, items: []const u64) Sum {
        return .{ .items = items, .op = number(c, 0) };
    }
    pub fn print(c: *Ctx, comptime f: []const u8, args: anytype) void {
        c.out.print(std.heap.page_allocator, f, args) catch unreachable;
    }
};

pub fn Op(comptime T: type) type {
    return struct {
        c: *Ctx,
        name: []const u8,
        value: T,
        left: ?u32 = null,
        stopped: bool = false,
        pub const WaitResult = Failure!T;
        pub const waits_for_promise = false;
        const Self = @This();
        pub fn wait_poll(o: *Self) ?WaitResult {
            if (o.left == null) {
                o.c.ops += 1;
                o.c.running += 1;
                o.c.print("{s};", .{o.name});
                o.left = o.c.polls;
            }
            if (o.left.? > 0 and !o.stopped) {
                o.left.? -= 1;
                return null;
            }
            o.c.running -= 1;
            if (o.stopped) return error.Gone;
            if (o.c.ops == o.c.fail_at) return error.Down;
            return o.value;
        }
        pub fn wait_stop(o: *Self) void {
            o.c.print("stop {s};", .{o.name});
            o.stopped = true;
        }
    };
}
/// The plain reading of a handler: it polls until the answer is there.
pub fn await(pending: anytype) Waited(@TypeOf(pending)) {
    // Another handler, in its plain reading, ran to its end already.
    if (@typeInfo(@TypeOf(pending)) == .error_union) return pending;
    var p = pending;
    while (true) if (p.wait_poll()) |v| return v;
}
fn Waited(comptime T: type) type {
    return if (@typeInfo(T) == .error_union) T else T.WaitResult;
}

pub fn find_user(c: *Ctx, team: u32) Op(User) {
    return .{ .c = c, .name = "find", .value = .{ .id = team + 1, .active = c.is_active } };
}
pub fn begin(c: *Ctx) Op(void) {
    return .{ .c = c, .name = "begin", .value = {} };
}
pub fn commit(c: *Ctx) Op(void) {
    return .{ .c = c, .name = "commit", .value = {} };
}
pub fn rollback(c: *Ctx) Op(void) {
    return .{ .c = c, .name = "rollback", .value = {} };
}
pub fn audit(c: *Ctx, total: u64) Op(u32) {
    c.print("total {d};", .{total});
    return .{ .c = c, .name = "audit", .value = 7 };
}
pub fn next_page(c: *Ctx, user: u32, page: u32) Op([]const Row) {
    c.print("page {d} {d};", .{ user, page });
    for (&c.rows, 0..) |*r, i| r.amount = 10 + i * 100 + page;
    return .{ .c = c, .name = "rows", .value = if (page < 5) c.rows[0..4] else c.rows[0..0] };
}
pub fn number(c: *Ctx, n: u64) Op(u64) {
    c.print("number {d};", .{n});
    return .{ .c = c, .name = "number", .value = n };
}
/// Changes the number before it answers.
pub fn bump(c: *Ctx, n: *u64) Op(u64) {
    n.* += 100;
    return .{ .c = c, .name = "bump", .value = n.* };
}
pub fn list(c: *Ctx) Op([]const u64) {
    return .{ .c = c, .name = "list", .value = &.{ 3, 1, 2 } };
}

/// Reads its list only when it answers, as a query that a loop sends later does.
pub const Sum = struct {
    items: []const u64,
    more: []const u64 = &.{},
    op: Op(u64),
    pub const WaitResult = Failure!u64;
    pub const waits_for_promise = false;
    pub fn wait_poll(s: *Sum) ?WaitResult {
        const answer = s.op.wait_poll() orelse return null;
        var total = answer catch |err| return err;
        for (s.items) |n| total = total *% 3 +% n;
        for (s.more) |n| total +%= n;
        return total % 1000;
    }
    pub fn wait_stop(s: *Sum) void {
        s.op.wait_stop();
    }
};
pub fn sum(c: *Ctx, items: []const u64) Sum {
    return c.sum(items);
}
pub const Query = struct { items: []const u64, more: []const u64 };
pub fn query(c: *Ctx, q: Query) Sum {
    return .{ .items = q.items, .more = q.more, .op = number(c, q.items.len) };
}
