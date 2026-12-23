//! Finds a pointer to a value that has no name, such as `&.{ id, name }`. Zig keeps such a value
//! until the function ends. The pieces of a function each have a stack of their own, so the
//! value goes to the frame when a wait or a local can hold the pointer.
const std = @import("std");
const core = @import("lower.zig");
const reader = @import("reader.zig");
const reader_part = @import("reader_part.zig");
const reader_value = @import("reader_value.zig");
const Node = std.zig.Ast.Node.Index;
const Stmt = core.Stmt;
const Reader = reader.Reader;
const Error = reader.Error;
const Want = reader.Want;

pub fn ungrouped(r: *Reader, n: Node) Node {
    var at = n;
    while (r.tree.nodeTag(at) == .grouped_expression) at = r.tree.nodeData(at).node_and_token[0];
    return at;
}

/// What the fields of `n` belong to: `a` in `a.b.?.c`.
pub fn root_of(r: *Reader, n: Node) Node {
    var at = ungrouped(r, n);
    while (true) switch (r.tree.nodeTag(at)) {
        .field_access, .unwrap_optional => at = ungrouped(r, r.tree.nodeData(at).node_and_token[0]),
        else => return at,
    };
}

pub fn is_place(r: *Reader, n: Node) bool {
    return switch (r.tree.nodeTag(n)) {
        .identifier, .field_access, .unwrap_optional, .array_access, .deref => true,
        else => false,
    };
}

/// Whether an expression makes a value, and does not name one that is somewhere already.
pub fn is_made_here(r: *Reader, n: Node) bool {
    return switch (r.tree.nodeTag(n)) {
        .identifier, .array_access, .deref, .string_literal, .enum_literal => false,
        else => true,
    };
}

/// Whether `n` is `&` and a value that this expression makes.
pub fn is_temporary(r: *Reader, n: Node) bool {
    if (r.tree.nodeTag(n) != .address_of) return false;
    const inner = ungrouped(r, r.tree.nodeData(n).node);
    return is_made_here(r, inner) and !is_place(r, inner) and !is_literal(r, inner);
}

/// Whether the compiler knows the whole of a value: it then lives in the program itself.
fn is_literal(r: *Reader, n: Node) bool {
    for (r.tree.firstToken(n)..r.tree.lastToken(n) + 1) |i| {
        const t: std.zig.Ast.TokenIndex = @intCast(i);
        switch (r.tree.tokenTag(t)) {
            // A name after a dot is a field or an enum literal.
            .identifier => if (r.tree.tokenTag(t - 1) != .period) return false,
            .builtin, .l_paren, .keyword_if, .keyword_switch => return false,
            else => {},
        }
    }
    return true;
}

/// Whether `n` holds a temporary, outside the statements of a block and outside a return.
pub fn has_temporary(r: *Reader, n: Node) bool {
    const first = r.tree.firstToken(n);
    const last = r.tree.lastToken(n);
    for (r.nodes.first..r.nodes.end) |i| {
        const inner: Node = @enumFromInt(i);
        if (!r.inside(inner, first, last)) continue;
        if (!is_temporary(r, inner) and !calls_temporary(r, inner)) continue;
        if (is_reached(r, inner, n)) return true;
    }
    return false;
}

/// Whether a statement assigns something that can hold a temporary, so that it needs steps.
pub fn stores_temporary(r: *Reader, n: Node) bool {
    const first = r.tree.firstToken(n);
    const last = r.tree.lastToken(n);
    for (r.nodes.first..r.nodes.end) |i| {
        const inner: Node = @enumFromInt(i);
        if (r.tree.nodeTag(inner) != .assign or !r.inside(inner, first, last)) continue;
        const to, const value = r.tree.nodeData(inner).node_and_node;
        const is_discard = std.mem.eql(u8, r.tree.getNodeSource(to), "_");
        if (!is_discard and has_temporary(r, value)) return true;
    }
    return false;
}

/// Whether `n` calls a method of a value that it makes: `id.text().slice()`.
fn calls_temporary(r: *Reader, n: Node) bool {
    var one: [1]Node = undefined;
    const callee = if (r.tree.nodeTag(n) == .address_of)
        ungrouped(r, r.tree.nodeData(n).node)
    else
        (r.tree.fullCall(&one, n) orelse return false).ast.fn_expr;
    if (r.tree.nodeTag(callee) != .field_access) return false;
    return is_made_here(r, root_of(r, callee));
}

/// Whether the value of `n` can hold what `inner` gives.
fn is_reached(r: *Reader, inner: Node, n: Node) bool {
    const first = r.tree.firstToken(inner);
    const last = r.tree.lastToken(inner);
    var nearest = n;
    var width: usize = std.math.maxInt(usize);
    for (r.nodes.first..r.nodes.end) |i| {
        const m: Node = @enumFromInt(i);
        if (m == inner or !hides(r, m) or !r.inside(m, r.tree.firstToken(n), r.tree.lastToken(n))) continue;
        if (r.tree.firstToken(m) > first or r.tree.lastToken(m) < last) continue;
        const own = r.tree.lastToken(m) - r.tree.firstToken(m);
        if (own < width) {
            nearest = m;
            width = own;
        }
    }
    return width == std.math.maxInt(usize) or r.tree.nodeTag(nearest) == .@"break";
}

fn hides(r: *Reader, m: Node) bool {
    return switch (r.tree.nodeTag(m)) {
        .@"return", .@"break", .@"comptime", .block, .block_semicolon, .block_two, .block_two_semicolon => true,
        .builtin_call_two, .builtin_call_two_comma => std.mem.eql(u8, r.tree.tokenSlice(r.tree.nodeMainToken(m)), "@TypeOf"),
        else => {
            var two: [2]Node = undefined;
            return r.tree.fullContainerDecl(&two, m) != null;
        },
    };
}

/// Moves the value of `&value` to the frame, and points there.
pub fn pin(r: *Reader, n: Node, want: Want) Error!*const Stmt {
    const inner = ungrouped(r, r.tree.nodeData(n).node);
    var two: [2]Node = undefined;
    const has_no_type = if (r.tree.fullStructInit(&two, inner)) |init|
        init.ast.type_expr == .none
    else if (r.tree.fullArrayInit(&two, inner)) |init|
        init.ast.type_expr == .none
    else
        false;
    if (!has_no_type) {
        const before = try r.prepare(inner, .{ .lasts = true });
        const l = try r.declare("made", false, try r.typed("{s}", inner));
        return r.seq(before, try store(r, n, inner, l));
    }
    const ty = want.ty orelse {
        // The compiler then shows that the value is known before the program runs.
        if (is_known(r, inner)) {
            try r.replace(n, try r.fmt("comptime {s}", .{r.tree.getNodeSource(n)}));
            return r.make(.skip);
        }
        return r.refuse(r.tree.firstToken(n), "a wait can outlive this value: give it a name and a type");
    };
    const count = (try reader_part.parts(r, inner, .{})).?.len;
    const l = try r.declare("made", false, try r.fmt("_s.Pointed({s}, {d}, {s})", .{ ty, count, try r.typed("{s}", inner) }));
    const before = try r.prepare(inner, .{ .lasts = true, .ty = try r.fmt("_T_{s}", .{l.field}) });
    return r.seq(before, try store(r, n, inner, l));
}

fn is_known(r: *Reader, n: Node) bool {
    if (!reader_part.is_outside(r, n)) return false;
    for (r.tree.firstToken(n)..r.tree.lastToken(n) + 1) |t|
        if (r.tree.tokenTag(@intCast(t)) == .l_paren) return false;
    return true;
}

fn store(r: *Reader, n: Node, inner: Node, l: reader.Local) Error!*const Stmt {
    var x = r.new_text();
    try x.write(try r.fmt("_f.{s} = ", .{l.field}));
    try r.copy_node(&x, inner);
    try x.write(";");
    try r.replace_kept(n, try r.fmt("@as(*const _T_{s}, &_f.{s})", .{ l.field, l.field }));
    return r.act(&x, false);
}
