//! A handler as a program writes it: `await(x)` waits for x and gives its result.
const std = @import("std");
const db = @import("database");
const await = db.await;

pub const Reply = struct { total: u64, names: u32 };

pub fn report(ctx: *db.Ctx, team: u32, limit: u32) !Reply {
    const user = try await(db.find_user(ctx, team));
    if (!user.active) return error.PermissionDenied;
    try await(db.begin(ctx));
    errdefer await(db.rollback(ctx)) catch |e| ctx.log(e);
    defer ctx.closed += 1;
    var total: u64 = 0;
    var names: u32 = 0;
    var page: u32 = 0;
    while (page < limit) : (page += 1) {
        const rows = try await(db.next_page(ctx, user.id, page));
        if (rows.len == 0) break;
        for (rows) |row| {
            if (row.amount == 13) continue;
            total += row.amount;
        }
        if (total > 1000) {
            const extra = await(db.audit(ctx, total)) catch |failure| {
                ctx.log(failure);
                return error.AuditFailed;
            };
            names += extra;
        }
    }
    try await(db.commit(ctx));
    return .{ .total = total, .names = names };
}
