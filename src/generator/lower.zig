//! The translation of a handler into a state machine. `Lowering.lower` repeats `Oruga.lower` of
//! proofs/Oruga/Lower.lean, which Lean proves right. `lower_test.zig` compares the two.
const std = @import("std");
const Gpa = std.mem.Allocator;

pub const Exit = union(enum) {
    next,
    brk: u32,
    cont: u32,
    ret: bool,

    pub fn eql(a: Exit, b: Exit) bool {
        return std.meta.eql(a, b);
    }
    fn goes_on(x: Exit) bool {
        return x == .next or (x == .cont and x.cont == 0);
    }
    fn leave_loop(x: Exit) Exit {
        return switch (x) {
            .brk => |n| if (n == 0) .next else .{ .brk = n - 1 },
            .cont => |n| if (n == 0) x else .{ .cont = n - 1 },
            else => x,
        };
    }
    /// Whether an exit runs a deferred statement.
    fn runs(x: Exit, err_only: bool) bool {
        return !err_only or x.eql(.{ .ret = true });
    }
};

pub const Stmt = union(enum) {
    skip,
    act: struct { id: u32, exits: []const Exit },
    wait: u32,
    seq: [2]*const Stmt,
    ite: struct { c: u32, yes: *const Stmt, no: *const Stmt },
    loop: struct { body: *const Stmt, post: *const Stmt },
    scope: struct { err_only: bool, d: *const Stmt, rest: *const Stmt },
};

/// Where each exit goes: Lean's `env`.
pub const Env = union(enum) {
    top,
    all: u32,
    seq: struct { up: *const Env, mid: u32 },
    loop: struct { up: *const Env, on: u32 },
    scope: struct { up: *const Env, err_only: bool, copies: []const Exit, first: u32, size: u32 },

    /// The arms that end the machine.
    fn ending(x: Exit) u32 {
        if (x != .ret) return 0;
        return if (x.ret) 2 else 1;
    }

    pub fn get(env: *const Env, x: Exit) u32 {
        return switch (env.*) {
            .top => ending(x),
            .all => |l| l,
            .seq => |e| if (x == .next) e.mid else e.up.get(x),
            .loop => |e| if (x.goes_on()) e.on else e.up.get(x.leave_loop()),
            .scope => |e| if (x.runs(e.err_only)) e.first + index_of(e.copies, x) * e.size else e.up.get(x),
        };
    }
};

pub const Instr = union(enum) {
    goto: u32,
    act: struct { id: u32, exits: []const Exit, env: *const Env },
    branch: struct { c: u32, yes: u32, no: u32 },
    wait: struct { id: u32, next: u32, cut: ?u32 },
    done: enum { finished, returned, failed },
};

fn index_of(xs: []const Exit, x: Exit) u32 {
    for (xs, 0..) |y, i| if (y.eql(x)) return @intCast(i);
    return @intCast(xs.len);
}

pub const Lowering = struct {
    gpa: Gpa,
    code: std.ArrayList(Instr) = .empty,

    fn put(l: *Lowering, comptime T: type, v: T) !*const T {
        const p = try l.gpa.create(T);
        p.* = v;
        return p;
    }

    fn join(l: *Lowering, xs: []const Exit, ys: []const Exit) ![]const Exit {
        var out: std.ArrayList(Exit) = .empty;
        try out.appendSlice(l.gpa, xs);
        for (ys) |y| if (index_of(xs, y) == xs.len) try out.append(l.gpa, y);
        return out.items;
    }

    pub fn exits(l: *Lowering, cl: bool, s: *const Stmt) Gpa.Error![]const Exit {
        const next: []const Exit = &.{.next};
        switch (s.*) {
            .skip => return next,
            .act => |a| return l.join(a.exits[0..1], a.exits[1..]),
            .wait => return if (cl) next else &.{ .next, .{ .ret = true } },
            .seq => |p| {
                var out: std.ArrayList(Exit) = .empty;
                for (try l.exits(cl, p[0])) |x| if (x != .next) try out.append(l.gpa, x);
                return l.join(out.items, try l.exits(cl, p[1]));
            },
            .ite => |p| return l.join(try l.exits(cl, p.yes), try l.exits(cl, p.no)),
            .loop => |p| {
                var out: std.ArrayList(Exit) = .empty;
                for (try l.join(try l.exits(cl, p.body), try l.exits(cl, p.post))) |x|
                    if (!x.goes_on()) try out.append(l.gpa, x.leave_loop());
                return out.items;
            },
            .scope => |p| return l.exits(cl, p.rest),
        }
    }

    fn copies(l: *Lowering, cl: bool, err_only: bool, rest: *const Stmt) ![]const Exit {
        var out: std.ArrayList(Exit) = .empty;
        for (try l.exits(cl, rest)) |x| if (x.runs(err_only)) try out.append(l.gpa, x);
        return out.items;
    }

    pub fn size(l: *Lowering, cl: bool, s: *const Stmt) Gpa.Error!u32 {
        return switch (s.*) {
            .skip, .act, .wait => 1,
            .seq => |p| try l.size(cl, p[0]) + try l.size(cl, p[1]),
            .ite => |p| 1 + try l.size(cl, p.yes) + try l.size(cl, p.no),
            .loop => |p| try l.size(cl, p.body) + try l.size(cl, p.post),
            .scope => |p| try l.size(cl, p.rest) +
                @as(u32, @intCast((try l.copies(cl, p.err_only, p.rest)).len)) * try l.size(true, p.d),
        };
    }

    pub fn lower(l: *Lowering, cl: bool, env: *const Env, at: u32, s: *const Stmt) Gpa.Error!void {
        std.debug.assert(l.code.items.len == at);
        switch (s.*) {
            .skip => try l.code.append(l.gpa, .{ .goto = env.get(.next) }),
            .act => |a| try l.code.append(l.gpa, .{ .act = .{ .id = a.id, .exits = a.exits, .env = env } }),
            .wait => |w| try l.code.append(l.gpa, .{ .wait = .{
                .id = w,
                .next = env.get(.next),
                .cut = if (cl) null else env.get(.{ .ret = true }),
            } }),
            .seq => |p| {
                const mid = at + try l.size(cl, p[0]);
                try l.lower(cl, try l.put(Env, .{ .seq = .{ .up = env, .mid = mid } }), at, p[0]);
                try l.lower(cl, env, mid, p[1]);
            },
            .ite => |p| {
                const no = at + 1 + try l.size(cl, p.yes);
                try l.code.append(l.gpa, .{ .branch = .{ .c = p.c, .yes = at + 1, .no = no } });
                try l.lower(cl, env, at + 1, p.yes);
                try l.lower(cl, env, no, p.no);
            },
            .loop => |p| {
                const mid = at + try l.size(cl, p.body);
                try l.lower(cl, try l.put(Env, .{ .loop = .{ .up = env, .on = mid } }), at, p.body);
                try l.lower(cl, try l.put(Env, .{ .loop = .{ .up = env, .on = at } }), mid, p.post);
            },
            .scope => |p| {
                const xs = try l.copies(cl, p.err_only, p.rest);
                const first = at + try l.size(cl, p.rest);
                const n = try l.size(true, p.d);
                try l.lower(cl, try l.put(Env, .{ .scope = .{
                    .up = env,
                    .err_only = p.err_only,
                    .copies = xs,
                    .first = first,
                    .size = n,
                } }), at, p.rest);
                for (xs, 0..) |x, i|
                    try l.lower(true, try l.put(Env, .{ .all = env.get(x) }), first + @as(u32, @intCast(i)) * n, p.d);
            },
        }
    }

    pub fn compile(l: *Lowering, s: *const Stmt) ![]const Instr {
        try l.code.appendSlice(l.gpa, &.{ .{ .done = .finished }, .{ .done = .returned }, .{ .done = .failed } });
        try l.lower(false, try l.put(Env, .top), 3, s);
        return l.code.items;
    }
};
