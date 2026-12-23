//! Reads an expression that chooses what runs, such as an `if`, a `catch` or a block with a label,
//! when a part of it needs steps. Each way through it stores its value in a local of the frame.
const std = @import("std");
const core = @import("lower.zig");
const reader = @import("reader.zig");
const reader_value = @import("reader_value.zig");
const Ast = std.zig.Ast;
const Node = Ast.Node.Index;
const Stmt = core.Stmt;
const Reader = reader.Reader;
const Error = reader.Error;
const Local = reader.Local;

/// Whether `n` chooses what runs, and a part of it needs steps.
pub fn is_flow(r: *Reader, n: Node, want: reader.Want) bool {
    return switch (r.tree.nodeTag(n)) {
        .@"catch", .@"orelse", .bool_and, .bool_or => reader_value.needs_steps(r, r.tree.nodeData(n).node_and_node[1], want),
        else => (is_choice(r, n) or is_labeled(r, n)) and reader_value.needs_steps(r, n, want),
    };
}

pub fn is_choice(r: *Reader, n: Node) bool {
    return r.tree.fullIf(n) != null or r.tree.fullSwitch(n) != null or r.tree.fullWhile(n) != null or r.tree.fullFor(n) != null;
}

/// Whether `n` is a block with a label.
pub fn is_labeled(r: *Reader, n: Node) bool {
    var two: [2]Node = undefined;
    return r.tree.blockStatements(&two, n) != null and r.tree.tokenTag(r.tree.firstToken(n)) == .identifier;
}

/// The steps of such an expression. `dest` takes its value, or a statement needs none.
pub fn flow(r: *Reader, n: Node, dest: ?Local) Error!*const Stmt {
    if (r.tree.fullIf(n)) |i| return r.if_(i, dest);
    if (r.tree.fullWhile(n)) |w| return r.while_(n, w, dest);
    if (r.tree.fullFor(n)) |f| return r.for_(n, f, dest);
    if (r.tree.fullSwitch(n)) |s| return r.switch_(s, dest);
    return switch (r.tree.nodeTag(n)) {
        .@"catch", .@"orelse" => handled(r, n, dest),
        .bool_and, .bool_or => logic(r, n, dest),
        else => labeled(r, n, dest),
    };
}

/// The steps that evaluate `n` and store it in `dest`.
pub fn into(r: *Reader, n: Node, dest: ?Local) Error!*const Stmt {
    const l = dest orelse return r.body_of(n);
    const want: reader.Want = .{ .ty = try r.fmt("_T_{s}", .{l.field}), .lasts = true };
    if (r.is_flow(n, want)) return r.flow(n, l);
    var two: [2]Node = undefined;
    const is_block = r.tree.blockStatements(&two, n) != null and !is_labeled(r, n);
    if (is_block or r.is_exit(n)) return r.body_of(n);
    const before = try r.prepare(n, want);
    var x = r.new_text();
    try x.write(try r.fmt("_f.{s} = ", .{l.field}));
    try r.copy_node(&x, n);
    try x.write(";");
    return r.seq(before, try r.act(&x, false));
}

/// A block with a label is a loop that ends after one pass, so a `break` leaves both alike.
fn labeled(r: *Reader, n: Node, dest: ?Local) Error!*const Stmt {
    var two: [2]Node = undefined;
    const stmts = try r.gpa.dupe(Node, r.tree.blockStatements(&two, n).?);
    try r.enter(r.tree.firstToken(n), dest, false);
    const body = try r.block(stmts);
    _ = r.loops.pop();
    return r.make(.{ .loop = .{ .body = try r.seq(body, try leave(r)), .post = try r.make(.skip) } });
}

/// Leaves the nearest loop.
pub fn leave(r: *Reader) Error!*const Stmt {
    var x = r.new_text();
    try x.write("continue :_sw ");
    try x.exit(.{ .brk = 0 });
    try x.write(";");
    return r.act(&x, true);
}

/// `a and b` or `a or b`, where `b` waits.
fn logic(r: *Reader, n: Node, dest: ?Local) Error!*const Stmt {
    const lhs, const rhs = r.tree.nodeData(n).node_and_node;
    const l = dest orelse try r.declare("value", false, "bool");
    const first = try r.into(lhs, l);
    const second = try r.into(rhs, l);
    const skip = try r.make(.skip);
    const is_and = r.tree.nodeTag(n) == .bool_and;
    return r.seq(first, try r.choose(l, if (is_and) second else skip, if (is_and) skip else second));
}

/// `a catch b` or `a orelse b`, where `b` waits.
fn handled(r: *Reader, n: Node, dest: ?Local) Error!*const Stmt {
    const lhs, const rhs = r.tree.nodeData(n).node_and_node;
    const is_catch = r.tree.nodeTag(n) == .@"catch";
    const before = try r.prepare(lhs, .{ .lasts = dest != null });
    const flag = try r.declare("else", false, "bool");
    var x = r.new_text();
    try x.write("if (");
    try r.copy_node(&x, lhs);
    const depth = r.locals.items.len;
    defer r.locals.shrinkRetainingCapacity(depth);
    var error_local: ?Local = null;
    // `catch |name|`
    const bar = r.tree.nodeMainToken(n) + 1;
    if (is_catch and r.tree.tokenTag(bar) == .pipe) {
        const ty = try r.typed("if ({s}) |_| unreachable else |_e| _e", lhs);
        error_local = try r.bring(r.tree.tokenSlice(bar + 1), false, ty);
    }
    if (dest) |l|
        try x.write(try r.fmt(") |_v| {{ _f.{s} = _v; _f.{s} = false; }} else ", .{ l.field, flag.field }))
    else
        try x.write(try r.fmt(") |_v| {{ _v; _f.{s} = false; }} else ", .{flag.field}));
    if (error_local) |e|
        try x.write(try r.fmt("|_v| {{ _f.{s} = _v; _f.{s} = true; }}", .{ e.field, flag.field }))
    else
        try x.write(try r.fmt("{s}{{ _f.{s} = true; }}", .{ if (is_catch) "|_| " else "", flag.field }));
    const steps = try r.seq(before, try r.act(&x, false));
    return r.seq(steps, try r.choose(flag, try r.into(rhs, dest), try r.make(.skip)));
}
