//! Reads an assignment that waits. Zig finds the place on the left before it evaluates the right
//! side, and `a += b` also reads the old value of `a` first.
const std = @import("std");
const core = @import("lower.zig");
const reader = @import("reader.zig");
const Node = std.zig.Ast.Node.Index;
const Stmt = core.Stmt;
const Reader = reader.Reader;
const Error = reader.Error;

/// The operator of an assignment, as `+` of `+=`. It is empty for a plain one.
pub fn operator(r: *Reader, n: Node) ?[]const u8 {
    switch (r.tree.nodeTag(n)) {
        .assign, .assign_mul, .assign_div, .assign_mod, .assign_add, .assign_sub => {},
        .assign_shl, .assign_shl_sat, .assign_shr, .assign_bit_and, .assign_bit_xor, .assign_bit_or => {},
        .assign_mul_wrap, .assign_add_wrap, .assign_sub_wrap, .assign_mul_sat, .assign_add_sat, .assign_sub_sat => {},
        else => return null,
    }
    const text = r.tree.tokenSlice(r.tree.nodeMainToken(n));
    return text[0 .. text.len - 1];
}

pub fn assign(r: *Reader, n: Node, op: []const u8) Error!*const Stmt {
    const to, const value = r.tree.nodeData(n).node_and_node;
    const is_discard = std.mem.eql(u8, r.tree.getNodeSource(to), "_");
    // Nothing but the function changes its locals, so a late look at one gives the same.
    if (is_discard or is_local(r, if (op.len == 0) field_owner(r, to) else to)) {
        const want: reader.Want = .{ .ty = if (is_discard) null else try r.typed("{s}", to), .lasts = !is_discard and op.len == 0 };
        return r.seq(try r.prepare(value, want), try r.plain(n));
    }
    var steps = try r.seq(try r.prepare(to, .{}), try r.keep_place(to));
    const want: reader.Want = .{ .ty = try r.typed("{s}", to), .lasts = op.len == 0 };
    if (op.len == 0) return r.seq(try r.seq(steps, try r.prepare(value, want)), try r.plain(n));

    const old = try r.declare("old", false, want.ty.?);
    var before = r.new_text();
    try before.write(try r.fmt("_f.{s} = ", .{old.field}));
    try r.copy_node(&before, to);
    try before.write(";");
    steps = try r.seq(steps, try r.act(&before, false));
    steps = try r.seq(steps, try r.prepare(value, want));

    var x = r.new_text();
    try r.copy_node(&x, to);
    try x.write(try r.fmt(" = _f.{s} {s} ", .{ old.field, op }));
    // A number of bits to shift by has a type of its own.
    const is_shift = op[0] == '<' or op[0] == '>';
    try x.write(if (is_shift) "(" else try r.fmt("@as(_s.Operand(_T_{s}), ", .{old.field}));
    try r.copy_node(&x, value);
    try x.write(");");
    return r.seq(steps, try r.act(&x, false));
}

/// `a` in `a.b`, or the place itself.
fn field_owner(r: *Reader, to: Node) Node {
    return if (r.tree.nodeTag(to) == .field_access) r.tree.nodeData(to).node_and_token[0] else to;
}

fn is_local(r: *Reader, n: Node) bool {
    if (r.tree.nodeTag(n) != .identifier) return false;
    return r.find(r.tree.tokenSlice(r.tree.nodeMainToken(n))) != null;
}
