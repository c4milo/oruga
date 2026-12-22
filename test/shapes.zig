//! The other shapes a handler can take.
const db = @import("database");
const wait = db.wait;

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
    const rows = try wait(db.next_page(ctx, 1, page));
    if (rows.len == 0) return 0;
    return rows[0].amount;
}

pub fn shapes(ctx: *db.Ctx) !u64 {
    var at: u32 = 0;
    var sum: u64 = 0;
    outer: while (next_kind(&at)) |kind| {
        defer ctx.closed += 1;
        switch (kind) {
            .rows => |page| {
                for (0..3, "abc") |i, letter| {
                    defer wait(db.commit(ctx)) catch |e| ctx.log(e);
                    if (i == 1 and page == 2) continue :outer;
                    sum += letter + i;
                    const amount = wait(inner(ctx, page)) catch |e| {
                        ctx.log(e);
                        wait(db.rollback(ctx)) catch |again| {
                            ctx.log(again);
                            break :outer;
                        };
                        return e;
                    };
                    sum += amount;
                    if (page == 9) break;
                }
            },
            .audit => |total| if (wait(db.audit(ctx, total))) |n| {
                sum += n;
                _ = try wait(db.find_user(ctx, n));
            } else |failure| {
                ctx.log(failure);
                try wait(db.begin(ctx));
            },
            .none => {},
        }
    }
    if ((try wait(db.find_user(ctx, 3))).id != 4) return error.Wrong;
    {
        errdefer ctx.log(sum);
        try wait(db.commit(ctx));
    }
    return sum;
}

pub fn no_value(ctx: *db.Ctx) !void {
    try wait(db.begin(ctx));
}

pub fn forever(ctx: *db.Ctx) !void {
    while (true) try wait(db.begin(ctx));
}
