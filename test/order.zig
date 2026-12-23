//! Handlers whose waits sit anywhere in a statement. `order_test.zig` compares each one with its
//! machine, so what runs before a wait and after it must keep its order.
const db = @import("database");
const await = db.await;

const Pair = struct {
    a: u64,
    b: u64,
    fn sum(p: *const Pair) u64 {
        return p.a * 10 + p.b;
    }
    fn items(p: *const Pair) []const u64 {
        return @as(*const [2]u64, @ptrCast(p));
    }
    fn total(p: *const Pair, ctx: *db.Ctx) db.Sum {
        return db.sum(ctx, p.items());
    }
};

fn step(ctx: *db.Ctx, n: u64) u64 {
    ctx.log(n);
    return n;
}

fn pair(ctx: *db.Ctx, n: u64) Pair {
    ctx.log(n);
    return .{ .a = n, .b = n + 1 };
}

fn three(ctx: *db.Ctx, a: u64, b: u32, c: u64) u64 {
    ctx.print("three {d} {d} {d};", .{ a, b, c });
    return a + b + c;
}

fn checked(ctx: *db.Ctx, n: u64) db.Failure!u64 {
    ctx.log(n);
    return if (ctx.fail_at == 9) error.Gone else n;
}

pub fn operators(ctx: *db.Ctx) !u64 {
    var x: u64 = 3;
    const total = try await(db.number(ctx, 1)) + step(ctx, 2) * try await(db.number(ctx, 3));
    x += 1;
    const mixed = x + step(ctx, 4) + try await(db.number(ctx, x));
    return total + mixed;
}

pub fn arguments(ctx: *db.Ctx) !u64 {
    return three(ctx, step(ctx, 1), @intCast(step(ctx, 2)), try await(db.number(ctx, 3))) +
        three(ctx, try await(db.number(ctx, 4)), 5, try await(db.number(ctx, 6)));
}

pub fn nested(ctx: *db.Ctx) !u64 {
    return try await(db.number(ctx, step(ctx, 1) + try await(db.number(ctx, try await(db.number(ctx, 2))))));
}

pub fn failures(ctx: *db.Ctx) !u64 {
    errdefer |err| ctx.log(err);
    {
        errdefer |err| {
            ctx.log(err);
            await(db.rollback(ctx)) catch |other| ctx.log(other);
            ctx.log(err);
        }
        _ = three(ctx, try checked(ctx, 1), 2, try await(db.number(ctx, 3)));
    }
    return try await(db.number(ctx, 4)) + try checked(ctx, 5) + try await(db.number(ctx, 6));
}

pub fn structs(ctx: *db.Ctx) !u64 {
    const p: Pair = .{ .a = step(ctx, 1), .b = try await(db.number(ctx, 2)) };
    const list = [_]u64{ step(ctx, 3), try await(db.number(ctx, 4)), step(ctx, 5) };
    const q = Pair{ .a = try await(db.number(ctx, 6)), .b = p.a };
    return p.sum() + q.sum() + list[0] + list[1] + list[2];
}

pub fn places(ctx: *db.Ctx) !u64 {
    var list = [_]u64{ 1, 2, 3 };
    var p = pair(ctx, 1);
    const at = &p;
    list[step(ctx, 1)] = try await(db.number(ctx, 2));
    list[@intCast(try await(db.number(ctx, 1)) % 3)] = try await(db.number(ctx, 3));
    at.b = try await(db.number(ctx, 4));
    at.a += try await(db.bump(ctx, &at.a));
    list[step(ctx, 2)] *= try await(db.number(ctx, 5));
    list[0] <<= @intCast(try await(db.number(ctx, 1)) % 4);
    return p.sum() + list[0] + list[1] + list[2] + list[@intCast(try await(db.number(ctx, 7)) % 3)];
}

/// Each list here is made where it is used, and the wait reads it after the other polls.
pub fn pointers(ctx: *db.Ctx, n: u64) !u64 {
    const first = try await(db.sum(ctx, &.{ n, step(ctx, n + 1) }));
    const args: []const u64 = &.{ first, n };
    const query = db.sum(ctx, &.{ n, n, first });
    const second = try await(db.sum(ctx, args));
    const third = try await(query);
    const fourth = try await(db.sum(ctx, &[_]u64{ n, second }));
    const fifth = try await(db.query(ctx, .{ .items = &.{ fourth, n }, .more = &.{} }));
    const sixth = try await(pair(ctx, n).total(ctx));
    const slice = pair(ctx, n).items();
    const seventh = try await(db.sum(ctx, slice));
    const eighth = try await(ctx.sum(&.{ n, sixth }));
    return first + second * 3 + third * 5 + fourth * 7 + fifth * 11 + sixth * 13 + seventh * 17 + eighth;
}

pub fn choices(ctx: *db.Ctx, kind: u32) !u64 {
    const a = if (kind == 0) try await(db.number(ctx, 1)) else if (kind == 1) 5 else step(ctx, 6);
    const b: u64 = switch (kind) {
        0 => 7,
        1 => try await(db.number(ctx, 2)),
        else => |k| k + try await(db.number(ctx, 3)),
    };
    const c = if (kind == 2) null else @as(?u64, a);
    const d = c orelse try await(db.number(ctx, 4));
    const e = checked(ctx, 5) catch try await(db.number(ctx, 6));
    const f = kind == 1 or try await(db.number(ctx, 7)) > 7;
    if (f and try await(db.number(ctx, 8)) % 2 == 0) ctx.log(a);
    return three(ctx, a, if (f) 1 else @intCast(try await(db.number(ctx, 9))), b) + d + e;
}

pub fn blocks(ctx: *db.Ctx, kind: u32) !u64 {
    const found = found: {
        defer ctx.log(kind);
        if (kind == 0) break :found try await(db.number(ctx, 1));
        const other = try await(db.number(ctx, 2));
        if (kind == 1) break :found other;
        break :found other + 1;
    };
    done: {
        if (kind == 2) break :done;
        try await(db.commit(ctx));
    }
    outer: for (0..3) |i| {
        const n = value: {
            if (i == kind) continue;
            if (i == 2) break :outer;
            break :value try await(db.number(ctx, i));
        };
        ctx.log(n);
    }
    return found;
}

pub fn loops(ctx: *db.Ctx, kind: u32) !u64 {
    const list = [_]u64{ 4, 5, 6 };
    const at = for (list, 0..) |item, i| {
        if (try await(db.number(ctx, item)) == 5 + kind) break i;
    } else list.len;
    var n: u64 = 0;
    const last: u64 = while (n < 3) : (n += 1) {
        if (n == kind) break try await(db.number(ctx, n));
    } else try await(db.number(ctx, 9));
    for (try await(db.list(ctx)), 0..) |item, i| n += try await(db.number(ctx, item + i));
    var left: u32 = 3;
    while (next(&left)) |k| : (n += k) try await(db.commit(ctx)) else |err| ctx.log(err);
    return at * 100 + last + n;
}

/// The `else` of an inner loop leaves the outer one.
pub fn outer_loops(ctx: *db.Ctx, kind: u32) !u64 {
    var n: u64 = 0;
    outer: for (0..2) |i| {
        for (0..2) |j| {
            if (try await(db.number(ctx, i + j)) == kind) break;
        } else {
            ctx.log(i);
            if (kind == 5) continue :outer;
            break;
        }
        n += 1;
    }
    return n;
}

fn next(left: *u32) error{Empty}!u32 {
    left.* -= 1;
    return if (left.* == 0) error.Empty else left.*;
}

pub fn ends(ctx: *db.Ctx, kind: u32) !u64 {
    try await(db.commit(ctx));
    if (kind == 9) unreachable;
    if (kind == 10) @panic("no");
    const n = if (kind == 1) return try await(db.number(ctx, 1)) else kind;
    return switch (n) {
        0 => error.Wrong,
        2 => 5,
        else => unreachable,
    };
}

/// Each case returns, so nothing runs after the `switch`.
pub fn each_case_returns(ctx: *db.Ctx, kind: u32) !u64 {
    switch (kind) {
        0 => return try await(db.number(ctx, 1)),
        1 => {
            try await(db.commit(ctx));
            return error.Wrong;
        },
        else => return kind,
    }
}

/// Only a `return` ends the loop.
pub fn endless(ctx: *db.Ctx, kind: u32) !u64 {
    var n: u64 = 0;
    while (true) : (n += 1) {
        if (try await(db.number(ctx, @intCast(n))) == kind) return n;
        if (n == 4) continue;
        if (n > 6) return error.Wrong;
    }
}
