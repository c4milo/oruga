//! Keeps the order of an expression that waits. Zig evaluates the parts of an expression from left
//! to right, and a wait can sit in any of them. So what runs before a wait goes to the frame, and
//! the expression reads it from there after the wait.
const std = @import("std");
const core = @import("lower.zig");
const reader = @import("reader.zig");
const reader_part = @import("reader_part.zig");
const reader_pointer = @import("reader_pointer.zig");
const Node = std.zig.Ast.Node.Index;
const Stmt = core.Stmt;
const Reader = reader.Reader;
const Error = reader.Error;
const Local = reader.Local;
const Part = reader_part.Part;

/// What the user of an expression says about it.
pub const Want = struct {
    /// The type that it must have, where the source says one.
    ty: ?[]const u8 = null,
    /// Whether a pointer in its value must outlive the statement: a wait or a local keeps it.
    lasts: bool = false,
};

/// Whether an expression needs statements of its own before it.
pub fn needs_steps(r: *Reader, n: Node, want: Want) bool {
    return r.has_wait(n) or (want.lasts and reader_pointer.has_temporary(r, n));
}

/// Runs each wait of an expression and keeps what runs before it, so that a copy of the
/// expression has nothing left to wait for.
pub fn prepare(r: *Reader, n: Node, want: Want) Error!*const Stmt {
    if (!needs_steps(r, n, want)) return r.make(.skip);
    if (r.is_wait(n)) return wait(r, n);
    if (r.is_flow(n, want)) {
        const l = try r.declare("value", false, want.ty orelse try r.typed("{s}", n));
        const steps = try r.flow(n, l);
        try r.replace_kept(n, try r.fmt("_f.{s}", .{l.field}));
        return steps;
    }
    if (want.lasts and reader_pointer.is_temporary(r, n)) return reader_pointer.pin(r, n, want);
    return prepare_parts(r, n, want);
}

fn prepare_parts(r: *Reader, n: Node, want: Want) Error!*const Stmt {
    const parts = try reader_part.parts(r, n, want) orelse
        return r.refuse(r.tree.firstToken(n), "this expression cannot hold a wait: give the result of the wait a name");
    var count: usize = 0;
    for (parts, 1..) |p, i| {
        if (needs_steps(r, p.node, want) or is_pinned(r, p, want)) count = i;
    }
    var steps = try r.make(.skip);
    for (parts[0..count], 1..) |p, i| {
        const inner: Want = .{ .lasts = want.lasts, .ty = if (p.ty) |ty| try reader_part.type_of(r, ty) else null };
        steps = try r.seq(steps, try r.prepare(p.node, inner));
        if (i < count or is_pinned(r, p, want)) steps = try r.seq(steps, try keep(r, p));
    }
    return steps;
}

/// Whether a method can return a pointer into this object, which would die with the statement.
fn is_pinned(r: *Reader, p: Part, want: Want) bool {
    return want.lasts and p.role == .object and reader_pointer.is_made_here(r, p.node);
}

/// Starts a wait on what `await` takes, and leaves its result in the frame.
fn wait(r: *Reader, n: Node) Error!*const Stmt {
    const op = try r.call_operand(n);
    const ty = try r.typed("{s}", op);
    const before = try r.prepare(op, .{ .lasts = true });
    const id: u32 = @intCast(r.waits.items.len);
    const mark = try r.mark(r.tree.lastToken(n));
    // Each call of a function of oruga.zig has a declaration of its own. All of them in `wait_poll` could
    // use more than the 1,000 branches that Zig allows by default.
    try r.decls.appendSlice(r.gpa, try r.fmt(
        \\    const _P{[id]d} = {[type]s};
        \\    const _R{[id]d} = _s.WaitResult(_P{[id]d});{[mark]s}
        \\    const _A{[id]d} = _s.is_promise_address(_P{[id]d});{[mark]s}
        \\    const _W{[id]d} = _s.has_promise_wait(_P{[id]d});{[mark]s}
        \\
    , .{ .id = id, .type = ty, .mark = mark }));
    try r.waits.append(r.gpa, .{ .mark = mark });
    var x = r.new_text();
    try x.write(try r.fmt("_f.w = .{{ .w{d} = ", .{id}));
    try r.copy_node(&x, op);
    try x.write(" };");
    try r.replace(n, try r.fmt("_f.r.r{d}", .{id}));
    const start = try r.seq(before, try r.act(&x, false));
    return r.seq(start, try r.make(.{ .wait = id }));
}

/// Keeps a part that runs before a wait. A part that no other code can change stays as written.
pub fn keep(r: *Reader, p: Part) Error!*const Stmt {
    if (reader_part.is_stable(r, p.node) or r.is_kept(p.node)) return r.make(.skip);
    if (p.role != .value) return keep_where(r, p);
    if (!r.is_replaced(p.node) and reader_part.is_composite(r, p.node)) {
        const parts = (try reader_part.parts(r, p.node, .{})).?;
        var steps = try r.make(.skip);
        for (parts) |inner| steps = try r.seq(steps, try keep(r, inner));
        return steps;
    }
    return save(r, p.node, .value);
}

/// Keeps where a part is. What it holds is read after the wait, as Zig does.
fn keep_where(r: *Reader, p: Part) Error!*const Stmt {
    const root = reader_pointer.root_of(r, p.node);
    return switch (r.tree.nodeTag(root)) {
        .identifier, .string_literal => r.make(.skip),
        .array_access, .deref => keep_place(r, p.node),
        else => save(r, p.node, p.role),
    };
}

/// Keeps a pointer to a place: `list[next()] = try await(...)` finds the item before the wait.
pub fn keep_place(r: *Reader, n: Node) Error!*const Stmt {
    const root = reader_pointer.root_of(r, n);
    var steps = try r.make(.skip);
    switch (r.tree.nodeTag(root)) {
        .identifier => {},
        .array_access, .deref => for ((try reader_part.parts(r, root, .{})).?) |inner| {
            steps = try r.seq(steps, try keep(r, inner));
        },
        else => steps = try save(r, root, .object),
    }
    const l = try r.declare("place", false, try r.typed("&({s})", n));
    var x = r.new_text();
    try x.write(try r.fmt("_f.{s} = &(", .{l.field}));
    try r.copy_node(&x, n);
    try x.write(");");
    try r.replace_kept(n, try r.fmt("_f.{s}.*", .{l.field}));
    return r.seq(steps, try r.act(&x, false));
}

/// Moves the value of an expression to the frame. A type or a number with no size cannot go
/// there, so such an expression stays as written: it is the same at each time.
pub fn save(r: *Reader, n: Node, role: reader_part.Role) Error!*const Stmt {
    const can_be_static = !r.is_replaced(n) and reader_part.is_outside(r, n);
    const l = try r.declare_saved("value", try r.typed("{s}", n), can_be_static);
    var x = r.new_text();
    if (can_be_static) try x.write(try r.fmt("if (!_S_{s}) ", .{l.field}));
    try x.write(try r.fmt("_f.{s} = ", .{l.field}));
    try r.copy_node(&x, n);
    try x.write(";");
    const steps = try r.act(&x, false);
    const kept = if (role == .object)
        try r.fmt("_s.object(&_f.{s})", .{l.field})
    else
        try r.fmt("_f.{s}", .{l.field});
    try r.replace_kept(n, if (can_be_static)
        try r.fmt("(if (_S_{s}) {s} else {s})", .{ l.field, r.tree.getNodeSource(n), kept })
    else
        kept);
    return steps;
}
