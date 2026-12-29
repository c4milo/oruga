//! Reads a `while` and a `for` that wait.
const std = @import("std");
const core = @import("lower.zig");
const reader = @import("reader.zig");
const Ast = std.zig.Ast;
const Node = Ast.Node.Index;
const Stmt = core.Stmt;
const Reader = reader.Reader;
const Error = reader.Error;
const Local = reader.Local;

pub fn while_(r: *Reader, n: Node, w: Ast.full.While, dest: ?Local) Error!*const Stmt {
    if (w.inline_token != null) return r.refuse(r.tree.firstToken(n), "an inline loop cannot wait");
    const depth = r.locals.items.len;
    defer r.locals.shrinkRetainingCapacity(depth);
    const before = try r.prepare(w.ast.cond_expr, .{});
    // A loop with no `else` keeps no flag, because each pass would pay for it.
    const flag = if (w.ast.else_expr != .none) try r.declare("more", false, "bool") else null;
    var x = r.new_text();
    try x.write("if (");
    try r.copy_node(&x, w.ast.cond_expr);
    const store = try r.capture(w.payload_token, "if ({s}) |_v| _v else unreachable", w.ast.cond_expr, w.error_token != null);
    try x.write(try r.fmt(") {s}{{ {s}", .{ store.bar, store.text }));
    if (flag) |l| try x.write(try r.fmt("_f.{s} = true; ", .{l.field}));
    try x.write("} else ");
    // The step after a pass can use what the condition gave.
    const post = if (w.ast.cont_expr.unwrap()) |c| try r.body_of(c) else try r.make(.skip);
    try r.enter(w.label_token, dest, true);
    const body = try r.body_of(w.ast.then_expr);
    _ = r.loops.pop();

    r.locals.shrinkRetainingCapacity(depth);
    const other = try r.error_capture(w.error_token, w.ast.cond_expr);
    const pass = if (flag) |l| pass: {
        try x.write(try r.fmt("{s}{{ {s}_f.{s} = false; }}", .{ other.bar, other.text, l.field }));
        const last = try at_end(r, w.ast.else_expr.unwrap().?, dest);
        break :pass try r.seq(try r.act(&x, false), try r.choose(l, body, last));
    } else if (is_true(r, w)) body else pass: {
        try x.write(other.bar);
        try leave_now(&x);
        break :pass try r.seq(try r.act(&x, false), body);
    };
    return r.make(.{ .loop = .{ .body = try r.seq(before, pass), .post = post } });
}

/// Whether a loop is `while (true)`, which ends by a jump alone.
fn is_true(r: *Reader, w: Ast.full.While) bool {
    return w.payload_token == null and std.mem.eql(u8, r.tree.getNodeSource(w.ast.cond_expr), "true");
}

/// Ends the loop from inside the text of a step.
fn leave_now(x: *reader.Text) Error!void {
    try x.write("continue :_sw ");
    try x.exit(.{ .brk = 0 });
    try x.write(";");
}

/// What runs when the condition of a loop ends it: the `else`, whose jumps leave outer loops.
fn at_end(r: *Reader, n: Node, dest: ?Local) Error!*const Stmt {
    try r.enter(null, null, false);
    defer _ = r.loops.pop();
    return r.seq(try r.into(n, dest), try r.leave());
}

/// One `for` as it is read.
const For = struct {
    r: *Reader,
    index: Local,
    /// Runs once: the index and each input.
    start: *const Stmt,
    /// Runs in each pass: the captures.
    take: reader.Text,
    length: ?[]const u8 = null,
    captures: std.ArrayList(Local) = .empty,

    fn keep(f: *For, name: []const u8, ty: []const u8, value: Node) Error!Local {
        const kept = try f.r.declare(name, false, ty);
        f.start = try f.r.seq(f.start, try f.r.into(value, kept));
        return kept;
    }

    fn capture(f: *For, name: []const u8, ty: []const u8) Error!Local {
        const l = try f.r.declare(name, false, ty);
        try f.captures.append(f.r.gpa, l);
        return l;
    }

    /// One pass: `body` while an item is left, and then `last`, or the end of the loop.
    fn pass_of(f: *For, length: []const u8, body: *const Stmt, last: ?*const Stmt) Error!*const Stmt {
        const r = f.r;
        var next = r.new_text();
        const ending = last orelse {
            // One step tests the end and takes the captures, with no flag for each pass to store.
            try next.write(try r.fmt("if (_f.{s} >= {s}) ", .{ f.index.field, length }));
            try leave_now(&next);
            try next.write(f.take.out.items);
            return r.seq(try r.act(&next, false), body);
        };
        const more = try r.declare("more", false, "bool");
        try next.write(try r.fmt("_f.{s} = _f.{s} < {s};", .{ more.field, f.index.field, length }));
        const taken = try r.seq(try r.act(&f.take, false), body);
        return r.seq(try r.act(&next, false), try r.choose(more, taken, ending));
    }
};

pub fn for_(r: *Reader, n: Node, f: Ast.full.For, dest: ?Local) Error!*const Stmt {
    const first = r.tree.firstToken(n);
    if (f.inline_token != null) return r.refuse(first, "an inline loop cannot wait");
    const depth = r.locals.items.len;
    defer r.locals.shrinkRetainingCapacity(depth);
    const index = try r.declare("index", true, "usize");
    var zero = r.new_text();
    try zero.write(try r.fmt("_f.{s} = 0;", .{index.field}));
    var loop: For = .{ .r = r, .index = index, .start = try r.act(&zero, false), .take = r.new_text() };
    var t = f.payload_token;
    for (f.ast.inputs) |input| {
        const by_pointer = r.tree.tokenTag(t) == .asterisk;
        if (by_pointer) t += 1;
        const name = r.tree.tokenSlice(t);
        // The name and the comma after it.
        t += 2;
        if (r.tree.nodeTag(input) == .for_range)
            try read_range(&loop, input, name)
        else
            try read_items(&loop, input, name, by_pointer);
    }
    const length = loop.length orelse return r.refuse(first, "a for loop needs an end");
    // Reads the `else` first, because it cannot use the captures.
    const last = if (f.ast.else_expr.unwrap()) |e| try at_end(r, e, dest) else null;
    try r.locals.appendSlice(r.gpa, loop.captures.items);
    try r.enter(f.label_token, dest, true);
    const inner = try r.body_of(f.ast.then_expr);
    _ = r.loops.pop();
    var step = r.new_text();
    try step.write(try r.fmt("_f.{s} += 1;", .{index.field}));
    const pass = try loop.pass_of(length, inner, last);
    return r.seq(loop.start, try r.make(.{ .loop = .{ .body = pass, .post = try r.act(&step, false) } }));
}

/// `a..` or `a..b`.
fn read_range(f: *For, input: Node, name: []const u8) Error!void {
    const from, const to = f.r.tree.nodeData(input).node_and_opt_node;
    const start = try f.keep("in", "usize", from);
    if (to.unwrap()) |end| {
        const last = try f.keep("end", "usize", end);
        f.length = f.length orelse try f.r.fmt("_f.{s} - _f.{s}", .{ last.field, start.field });
    }
    if (std.mem.eql(u8, name, "_")) return;
    const l = try f.capture(name, "usize");
    try f.take.write(try f.r.fmt(" _f.{s} = _f.{s} + _f.{s};", .{ l.field, start.field, f.index.field }));
}

/// A slice, an array or a pointer to one.
fn read_items(f: *For, input: Node, name: []const u8, by_pointer: bool) Error!void {
    const written = try f.r.typed("{s}", input);
    const ty = if (by_pointer) try f.r.fmt("_s.ItemsByPointer({s})", .{written}) else written;
    const items = try f.keep("in", ty, input);
    f.length = f.length orelse try f.r.fmt("_f.{s}.len", .{items.field});
    if (std.mem.eql(u8, name, "_")) return;
    const address = if (by_pointer) "&" else "";
    const l = try f.capture(name, try f.r.fmt("@TypeOf({s}_s.value(_T_{s})[0])", .{ address, items.field }));
    try f.take.write(try f.r.fmt(" _f.{s} = {s}_f.{s}[_f.{s}];", .{ l.field, address, items.field, f.index.field }));
}
