//! The other shapes a handler can take.
const db = @import("database");
const await = db.await;

pub const Kind = union(enum) { rows: u32, audit: u64, none };
fn next_kind(i: *u32) ?Kind {
    i.* += 1;
    return switch (i.*) {
        1 => .{ .rows = 2 },
        2 => .{ .audit = 9 },
        3 => .none,
        4 => .{ .rows = 9 },
        else => null,
    };
}

pub fn inner(ctx: *db.Ctx, page: u32) db.Failure!u64 {
    defer ctx.log(page);
    const rows = try await(db.next_page(ctx, 1, page));
    if (rows.len == 0) return 0;
    return rows[0].amount;
}

/// A loop with a defer that waits, and a catch that waits inside another.
pub fn letters(ctx: *db.Ctx, page: u32) !u64 {
    var sum: u64 = 0;
    for (0..3, "abc") |i, letter| {
        defer await(db.commit(ctx)) catch |e| ctx.log(e);
        const amount = await(inner(ctx, page)) catch |e| {
            ctx.log(e);
            await(db.rollback(ctx)) catch |again| {
                ctx.log(again);
                break;
            };
            return e;
        };
        sum += amount + letter + i;
        if (page == 9) break;
    }
    return sum;
}

/// Nested loops, with jumps from the inner one to the outer one.
pub fn pages(ctx: *db.Ctx, first: u32) !u64 {
    var sum: u64 = 0;
    var page = first;
    outer: while (page < 10) : (page += 7) {
        for (0..3) |i| {
            defer ctx.closed += 1;
            if (i == 1 and page == 2) continue :outer;
            sum += await(letters(ctx, page)) catch |e| {
                ctx.log(e);
                break :outer;
            };
        }
    }
    return sum;
}

/// A switch in a loop, and an if that waits for what it captures.
pub fn shapes(ctx: *db.Ctx) !u64 {
    var at: u32 = 0;
    var sum: u64 = 0;
    while (next_kind(&at)) |kind| {
        defer ctx.closed += 1;
        switch (kind) {
            .rows => |page| sum += try await(pages(ctx, page)),
            .audit => |total| if (await(db.audit(ctx, total))) |n| {
                sum += n;
                _ = try await(db.find_user(ctx, n));
            } else |failure| {
                ctx.log(failure);
                try await(db.begin(ctx));
            },
            .none => continue,
        }
    }
    if ((try await(db.find_user(ctx, 3))).id != 4) return error.Wrong;
    {
        errdefer ctx.log(sum);
        try await(db.commit(ctx));
    }
    return sum;
}

fn fallback(ctx: *db.Ctx) db.Failure!u64 {
    ctx.log(ctx.closed);
    return if (ctx.closed == 0) 5 else error.Gone;
}

/// Captures by pointer, an errdefer in a block with no wait, and a return with a try after a wait that failed.
pub fn pointers(ctx: *db.Ctx) !u64 {
    var list = [_]u64{ 1, 2, 3 };
    for (&list, 1..) |*item, i| {
        ctx.closed += 1;
        const n = try await(db.audit(ctx, i));
        item.* += n;
    }
    for (list) |item| ctx.log(item);
    ctx.closed %= 3;
    const user = await(db.find_user(ctx, 2)) catch return try fallback(ctx);
    const team = await(db.find_user(ctx, user.id)) catch {
        ctx.closed = 1;
        return try fallback(ctx);
    };
    {
        errdefer ctx.log(ctx.closed);
        if (ctx.polls == 2) return error.Wrong;
    }
    return list[0] + team.id;
}

pub fn no_value(ctx: *db.Ctx) !void {
    try await(db.begin(ctx));
}

pub fn forever(ctx: *db.Ctx) !void {
    while (true) try await(db.begin(ctx));
}

/// A return with no value: alone, in each arm of an if, after a catch, in a switch, and in a loop that waits.
pub fn returns(ctx: *db.Ctx, kind: u32) !void {
    defer ctx.log(kind);
    try await(db.begin(ctx));
    if (kind == 1) return;
    if (kind == 2) return else ctx.log(ctx.closed);
    const user = await(db.find_user(ctx, 2)) catch return;
    switch (user.id + kind) {
        6 => return,
        else => ctx.closed += 1,
    }
    for (0..3) |i| {
        try await(db.commit(ctx));
        if (i == 1) return;
    }
    return;
}

fn describe(ctx: *db.Ctx, e: anyerror) anyerror {
    ctx.log(e);
    return error.Described;
}

/// Locals with no type, whose value uses a capture only in a return.
pub fn captures(ctx: *db.Ctx) !u64 {
    const first = await(db.find_user(ctx, 2)) catch |err| return describe(ctx, err);
    const second = await(db.find_user(ctx, first.id)) catch |err| {
        return describe(ctx, err);
    };
    const third = await(db.find_user(ctx, second.id)) catch |err| return fallback(ctx) catch |again| {
        ctx.log(again);
        return describe(ctx, err);
    };
    const fourth = await(db.find_user(ctx, third.id)) catch |err| {
        const code = @intFromError(err);
        return if (code == 0) 0 else err;
    };
    return first.id + second.id + third.id + fourth.id;
}

/// Strings of many lines: a comment after a line of one would become a part of it.
pub fn strings(ctx: *db.Ctx) ![]const u8 {
    const query =
        \\select id
        \\from users
    ;
    ctx.log(query.len); // A comment of the source.
    try await(db.commit(ctx));
    ctx.print(
        \\{d}
        \\
    , .{query.len});
    if (ctx.closed == 0) return
    \\none
    \\closed
    ;
    return query;
}
