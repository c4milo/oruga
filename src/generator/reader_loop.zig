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

pub fn while_(r: *Reader, n: Node, w: Ast.full.While) Error!*const Stmt {
    if (w.ast.else_expr != .none or w.inline_token != null)
        return r.refuse(r.tree.firstToken(n), "a loop that waits cannot be inline or have an else");
    const depth = r.locals.items.len;
    defer r.locals.shrinkRetainingCapacity(depth);
    try r.enter(w.label_token);
    defer _ = r.loops.pop();
    const post = if (w.ast.cont_expr.unwrap()) |c| try r.body_of(c) else try r.make(.skip);
    const before = try r.hoist(w.ast.cond_expr);
    var x = r.new_text();
    try x.write("if (");
    try r.copy_node(&x, w.ast.cond_expr);
    const store = try r.capture(w.payload_token, "if ({s}) |_v| _v else unreachable", w.ast.cond_expr, false);
    try x.write(try r.fmt(") {s}{{ {s}}} else continue :_sw ", .{ store.bar, store.text }));
    try x.exit(.{ .brk = 0 });
    try x.write(";");
    const test_ = try r.act(&x, false);
    const body = try r.seq(before, try r.seq(test_, try r.body_of(w.ast.then_expr)));
    return r.make(.{ .loop = .{ .body = body, .post = post } });
}

/// One `for` as it is read.
const For = struct {
    r: *Reader,
    index: Local,
    /// Runs once: the index and each input.
    start: reader.Text,
    /// Runs in each pass: the captures.
    take: reader.Text,
    length: ?[]const u8 = null,
    captures: std.ArrayList(Local) = .empty,

    fn keep(f: *For, name: []const u8, ty: []const u8, value: Node) Error!Local {
        const kept = try f.r.declare(name, false, ty);
        try f.start.write(try f.r.fmt(" _f.{s} = ", .{kept.field}));
        try f.r.copy_node(&f.start, value);
        try f.start.write(";");
        return kept;
    }

    fn capture(f: *For, name: []const u8, ty: []const u8) Error!Local {
        const l = try f.r.declare(name, false, ty);
        try f.captures.append(f.r.gpa, l);
        return l;
    }
};

pub fn for_(r: *Reader, n: Node, f: Ast.full.For) Error!*const Stmt {
    const first = r.tree.firstToken(n);
    if (f.ast.else_expr != .none or f.inline_token != null)
        return r.refuse(first, "a loop that waits cannot be inline or have an else");
    const depth = r.locals.items.len;
    defer r.locals.shrinkRetainingCapacity(depth);
    var loop: For = .{ .r = r, .index = try r.declare("index", true, "usize"), .start = r.new_text(), .take = r.new_text() };
    try loop.start.write(try r.fmt("_f.{s} = 0;", .{loop.index.field}));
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
    try r.locals.appendSlice(r.gpa, loop.captures.items);
    var next = r.new_text();
    try next.write(try r.fmt("if (_f.{s} >= {s}) continue :_sw ", .{ loop.index.field, length }));
    try next.exit(.{ .brk = 0 });
    try next.write(";");
    try next.write(loop.take.out.items);
    const begin = try r.act(&loop.start, false);
    try r.enter(f.label_token);
    defer _ = r.loops.pop();
    const body = try r.seq(try r.act(&next, false), try r.body_of(f.ast.then_expr));
    var step = r.new_text();
    try step.write(try r.fmt("_f.{s} += 1;", .{loop.index.field}));
    return r.seq(begin, try r.make(.{ .loop = .{ .body = body, .post = try r.act(&step, false) } }));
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
    const items = try f.keep("in", try f.r.typed("{s}", input), input);
    f.length = f.length orelse try f.r.fmt("_f.{s}.len", .{items.field});
    if (std.mem.eql(u8, name, "_")) return;
    const address = if (by_pointer) "&" else "";
    const l = try f.capture(name, try f.r.fmt("@TypeOf({s}_s.value(_T_{s})[0])", .{ address, items.field }));
    try f.take.write(try f.r.fmt(" _f.{s} = {s}_f.{s}[_f.{s}];", .{ l.field, address, items.field, f.index.field }));
}
