//! Copies the text of a function, with each local in the frame and each way out as a jump.
//! In a copy, `\x01`, the index of an exit and `\x02` stand for the arm that the exit goes to.
const std = @import("std");
const core = @import("lower.zig");
const reader = @import("reader.zig");
const source_lines = @import("source_lines.zig");
const Ast = std.zig.Ast;
const Node = Ast.Node.Index;
const Tok = Ast.TokenIndex;
const Exit = core.Exit;
const Reader = reader.Reader;
const Error = reader.Error;
const Local = reader.Local;

/// `code` writes what runs. `infer` writes an expression for `@TypeOf`, outside each function.
const Mode = enum { code, infer };

pub const mark_open = 1;
pub const mark_close = 2;
/// The first index byte, so that no index looks like a mark or a line end.
pub const mark_base = 32;

pub const Text = struct {
    r: *Reader,
    out: std.ArrayList(u8) = .empty,
    exits: std.ArrayList(Exit) = .empty,
    /// The locals that an `infer` copy names.
    used: std.ArrayList(Local) = .empty,
    /// The last token of the source that the text holds.
    last: ?Tok = null,

    pub fn write(x: *Text, s: []const u8) !void {
        try x.out.appendSlice(x.r.gpa, s);
    }

    pub fn exit(x: *Text, e: Exit) !void {
        const index = for (x.exits.items, 0..) |known, i| {
            if (known.eql(e)) break i;
        } else x.exits.items.len;
        if (index == x.exits.items.len) try x.exits.append(x.r.gpa, e);
        try x.out.appendSlice(x.r.gpa, &.{ mark_open, @intCast(index + mark_base), mark_close });
    }

    fn name(x: *Text, l: Local, mode: Mode) !void {
        if (mode == .code) return x.write(try x.r.fmt("_f.{s}", .{l.field}));
        try x.use(l);
        try x.write(l.name);
    }

    fn use(x: *Text, l: Local) !void {
        for (x.used.items) |known| if (std.mem.eql(u8, known.field, l.field)) return;
        try x.used.append(x.r.gpa, l);
    }
};

pub fn new_text(r: *Reader) Text {
    return .{ .r = r };
}

/// What one token changes to.
const Edit = struct {
    keyword: enum { keep, try_, return_, break_ } = .keep,
    /// What a `break` with a value leaves.
    left: ?Left = null,
    skip: Skip = .none,
    /// The last token that `skip` replaces.
    until: Tok = 0,
    closers: std.ArrayList(Closer) = .empty,
};

const Left = struct { exit: Exit, dest: Local };

const Skip = union(enum) { none, text: []const u8, return_void, exit: Exit };

/// What follows the last token of a `try` or a `return`.
const Closer = struct {
    /// The token that opened it.
    start: Tok,
    kind: enum { fail, unreach, paren, leave },
    left: ?Left = null,

    fn later(_: void, a: Closer, b: Closer) bool {
        return a.start > b.start;
    }
};

/// One copy in progress: tokens `first` to `last`.
const Copy = struct {
    r: *Reader,
    x: *Text,
    first: Tok,
    last: Tok,
    mode: Mode,
    edits: []Edit,

    fn at(c: *Copy, t: Tok) *Edit {
        return &c.edits[t - c.first];
    }

    fn replace(c: *Copy, n: Node, skip: Skip) void {
        const edit = c.at(c.r.tree.firstToken(n));
        edit.skip = skip;
        edit.until = c.r.tree.lastToken(n);
    }

    fn close_after(c: *Copy, n: Node, closer: Closer) !void {
        try c.at(c.r.tree.lastToken(n)).closers.append(c.r.gpa, closer);
    }
};

pub fn copy(r: *Reader, x: *Text, first: Tok, last: Tok, mode: Mode) Error!void {
    const edits = try r.gpa.alloc(Edit, last - first + 1);
    @memset(edits, .{});
    var c: Copy = .{ .r = r, .x = x, .first = first, .last = last, .mode = mode, .edits = edits };
    for (r.nodes.first..r.nodes.end) |i| {
        const n: Node = @enumFromInt(i);
        if (r.inside(n, first, last)) try plan(&c, n);
    }
    if (mode == .code) plan_hoists(&c);
    var t = first;
    while (t <= last) t = try put(&c, t) + 1;
    x.last = last;
}

fn plan(c: *Copy, n: Node) Error!void {
    const first = c.r.tree.firstToken(n);
    switch (c.r.tree.nodeTag(n)) {
        .@"try" => {
            c.at(first).keyword = .try_;
            try c.close_after(n, .{ .start = first, .kind = if (c.mode == .code) .fail else .unreach });
        },
        .@"return" => try plan_return(c, n),
        .@"break", .@"continue" => try plan_jump(c, n),
        .fn_decl => return c.r.refuse(first, "a function inside a function that waits is not supported"),
        else => {},
    }
    if (c.mode == .infer and c.r.is_wait(n)) try plan_wait_type(c, n);
}

fn plan_return(c: *Copy, n: Node) Error!void {
    if (c.mode == .infer) return c.replace(n, .{ .text = try never(c, n) });
    if (c.r.tree.nodeData(n).opt_node == .none) return c.replace(n, .return_void);
    const first = c.r.tree.firstToken(n);
    c.at(first).keyword = .return_;
    try c.close_after(n, .{ .start = first, .kind = .paren });
}

fn plan_jump(c: *Copy, n: Node) Error!void {
    const e = try loop_exit(c, n) orelse return;
    if (c.mode == .infer) return c.replace(n, .{ .text = try never(c, n) });
    const label, const value = c.r.tree.nodeData(n).opt_token_and_opt_node;
    if (value == .none) return c.replace(n, .{ .exit = e });
    const first = c.r.tree.firstToken(n);
    const loops = c.r.loops.items;
    const left: Left = .{ .exit = e, .dest = loops[loops.len - 1 - e.brk].dest orelse
        return c.r.refuse(first, "nothing takes the value of this break") };
    const edit = c.at(first);
    edit.keyword = .break_;
    edit.left = left;
    // `break :label value`: the label and its colon go too.
    if (label != .none) {
        edit.skip = .{ .text = "" };
        edit.until = first + 2;
    }
    try c.close_after(n, .{ .start = first, .kind = .leave, .left = left });
}

/// What stands for a return where only the type counts. Zig refuses a capture or a local that
/// nothing uses, so this names each one that the return used.
fn never(c: *Copy, n: Node) Error![]const u8 {
    const tree = c.r.tree;
    const first = tree.firstToken(n);
    const last = tree.lastToken(n);
    var out = c.r.new_text();
    try out.write("_s.never(.{");
    for (first..last + 1) |i| {
        const t: Tok = @intCast(i);
        if (!names_value(tree, t)) continue;
        const name = tree.tokenSlice(t);
        if (declares(tree, c.first, first, name) and !declares(tree, first, last + 1, name))
            try out.write(try c.r.fmt(" &{s},", .{name}));
    }
    try out.write(" })");
    return out.out.items;
}

/// Whether a token from `first` up to `end` declares `name`, as a local or as a capture.
fn declares(tree: *const Ast, first: Tok, end: Tok, name: []const u8) bool {
    for (first + 1..@max(first + 1, end)) |i| {
        const t: Tok = @intCast(i);
        if (tree.tokenTag(t) != .identifier or !std.mem.eql(u8, tree.tokenSlice(t), name)) continue;
        switch (tree.tokenTag(t - 1)) {
            .keyword_const, .keyword_var, .pipe => return true,
            .asterisk, .comma => if (tree.tokenTag(t + 1) == .pipe or tree.tokenTag(t - 2) == .pipe) return true,
            else => {},
        }
    }
    return false;
}

/// A wait has the type of its result.
fn plan_wait_type(c: *Copy, n: Node) Error!void {
    const pending = try c.r.call_operand(n);
    var inner = c.r.new_text();
    inner.used = c.x.used;
    try copy(c.r, &inner, c.r.tree.firstToken(pending), c.r.tree.lastToken(pending), .infer);
    c.x.used = inner.used;
    c.replace(n, .{ .text = try c.r.fmt("_s.value(_s.WaitResult(@TypeOf({s})))", .{inner.out.items}) });
}

/// The waits that run before this text left their results in the frame.
fn plan_hoists(c: *Copy) void {
    for (c.r.hoists.items) |h| {
        if (h.first < c.first or h.last > c.last) continue;
        const edit = c.at(h.first);
        // An expression that holds this one took its place.
        if (edit.skip != .none and edit.until > h.last) continue;
        // A `try` or a `return` that starts the expression went with it.
        edit.keyword = .keep;
        edit.skip = .{ .text = h.result };
        edit.until = h.last;
    }
}

/// Writes token `t`, or what replaces it, and returns the last token that it wrote.
fn put(c: *Copy, t: Tok) Error!Tok {
    const edit = c.at(t);
    const end = if (edit.skip == .none) t else edit.until;
    switch (edit.keyword) {
        .try_ => try c.x.write("("),
        .return_ => try put_return(c.x),
        .break_ => try c.x.write(try c.r.fmt("continue :_sw _b{d}: {{ _f.{s} = ", .{ t, edit.left.?.dest.field })),
        .keep => {},
    }
    if (edit.skip != .none)
        try put_skip(c.x, edit.skip)
    else if (edit.keyword == .keep)
        try put_token(c, t);
    const closers = c.at(end).closers.items;
    const takes_line = edit.skip == .none and source_lines.takes_line(c.r.tree.tokenTag(end));
    if (takes_line and (closers.len > 0 or end == c.last)) try c.x.write("\n");
    std.mem.sort(Closer, closers, {}, Closer.later);
    // A replaced text took the closers of what it held.
    for (closers) |closer| if (edit.skip == .none or edit.keyword == .break_ or closer.start < t) try close(c.r, c.x, closer);
    if (end < c.last) try source_lines.put_gap(c.r, &c.x.out, end);
    return end;
}

fn put_token(c: *Copy, t: Tok) Error!void {
    const slice = c.r.tree.tokenSlice(t);
    if (c.r.tree.tokenTag(t) == .builtin and std.mem.eql(u8, slice, "@This"))
        return c.r.refuse(t, "@This() inside a function that waits means the frame: name the type");
    if (names_value(c.r.tree, t)) if (c.r.find(slice)) |local| return c.x.name(local, c.mode);
    try c.x.write(slice);
}

fn put_skip(x: *Text, skip: Skip) !void {
    switch (skip) {
        .none => {},
        .text => |s| try x.write(s),
        .return_void => {
            // An expression, and not a block: a `;` can follow it.
            try put_return(x);
            try x.write("{})");
        },
        .exit => |e| {
            try x.write("continue :_sw ");
            try x.exit(e);
        },
    }
}

fn put_return(x: *Text) !void {
    try x.write("continue :_sw _f.wait_finish(");
    try x.exit(.{ .ret = false });
    try x.write(", ");
    try x.exit(.{ .ret = true });
    try x.write(", ");
}

fn close(r: *Reader, x: *Text, closer: Closer) !void {
    switch (closer.kind) {
        .paren => try x.write(")"),
        .leave => {
            try x.write(try r.fmt("; break :_b{d} ", .{closer.start}));
            try x.exit(closer.left.?.exit);
            try x.write("; }");
        },
        .unreach => try x.write(" catch unreachable)"),
        .fail => {
            r.serial += 1;
            try x.write(try r.fmt(" catch |_e{d}| {{ _f.result = _e{d}; continue :_sw ", .{ r.serial, r.serial }));
            try x.exit(.{ .ret = true });
            try x.write("; })");
        },
    }
}

/// Whether an identifier names a value, and not a field, a label or an enum literal.
fn names_value(tree: *const Ast, t: Tok) bool {
    if (tree.tokenTag(t) != .identifier) return false;
    if (t > 0 and tree.tokenTag(t - 1) == .period) return false;
    if (t > 1 and tree.tokenTag(t - 1) == .colon and is_jump(tree.tokenTag(t - 2))) return false;
    return !(tree.tokenTag(t + 1) == .colon and takes_label(tree.tokenTag(t + 2)));
}

fn is_jump(tag: std.zig.Token.Tag) bool {
    return tag == .keyword_break or tag == .keyword_continue;
}

fn takes_label(tag: std.zig.Token.Tag) bool {
    return switch (tag) {
        .keyword_while, .keyword_for, .keyword_inline, .l_brace, .keyword_switch => true,
        else => false,
    };
}

/// Where a `break` or a `continue` leaves the copied text, or null when it stays inside.
fn loop_exit(c: *Copy, n: Node) Error!?Exit {
    const tree = c.r.tree;
    const data = tree.nodeData(n).opt_token_and_opt_node;
    const label: ?[]const u8 = if (data[0].unwrap()) |t| tree.tokenSlice(t) else null;
    for (c.r.nodes.first..c.r.nodes.end) |i| {
        const m: Node = @enumFromInt(i);
        if (c.r.inside(m, c.first, c.last) and catches(tree, m, n, label)) return null;
    }
    const first = tree.firstToken(n);
    const depth = loop_depth(c.r, label) orelse return c.r.refuse(first, "no loop to leave here");
    return if (tree.nodeTag(n) == .@"break") .{ .brk = depth } else .{ .cont = depth };
}

/// Whether `m` is the loop or the block with a label that `n` jumps in.
fn catches(tree: *const Ast, m: Node, n: Node, label: ?[]const u8) bool {
    const body = loop_body(tree, m) orelse {
        return holds(tree, m, n) and label != null and has_label(tree, m, label.?);
    };
    return holds(tree, body, n) and (label == null or has_label(tree, m, label.?));
}

fn loop_body(tree: *const Ast, m: Node) ?Node {
    if (tree.fullWhile(m)) |w| return w.ast.then_expr;
    if (tree.fullFor(m)) |f| return f.ast.then_expr;
    return null;
}

fn holds(tree: *const Ast, outer: Node, inner: Node) bool {
    const t = tree.firstToken(inner);
    return t >= tree.firstToken(outer) and t <= tree.lastToken(outer);
}

fn has_label(tree: *const Ast, m: Node, label: []const u8) bool {
    const t = tree.firstToken(m);
    return tree.tokenTag(t) == .identifier and tree.tokenTag(t + 1) == .colon and
        std.mem.eql(u8, tree.tokenSlice(t), label);
}

fn loop_depth(r: *Reader, label: ?[]const u8) ?u32 {
    const loops = r.loops.items;
    for (0..loops.len) |depth| {
        const loop = loops[loops.len - 1 - depth];
        const wanted = label orelse if (loop.is_loop) return @intCast(depth) else continue;
        const own = loop.label orelse continue;
        if (std.mem.eql(u8, own, wanted)) return @intCast(depth);
    }
    return null;
}

pub fn copy_node(r: *Reader, x: *Text, n: Node) Error!void {
    return copy(r, x, r.tree.firstToken(n), r.tree.lastToken(n), .code);
}

/// A type as the source writes it. The comment at its end needs the line end after it.
pub fn type_text(r: *Reader, n: Node) Error![]const u8 {
    return r.fmt("{s}{s}\n    ", .{ r.tree.getNodeSource(n), try r.mark(r.tree.lastToken(n)) });
}

/// An expression that has the type of `shape` over `n`.
pub fn typed(r: *Reader, comptime shape: []const u8, n: Node) Error![]const u8 {
    var x = r.new_text();
    try copy(r, &x, r.tree.firstToken(n), r.tree.lastToken(n), .infer);
    var out = r.new_text();
    try out.write("@TypeOf(_b: {");
    for (x.used.items) |u| {
        try out.write(try r.fmt(" {s} {s} = _s.value(_T_{s});", .{ if (u.is_var) "var" else "const", u.name, u.field }));
        // A return can be all that uses it, and a return is not in the copy.
        try out.write(try r.fmt(" _ = &{s};", .{u.name}));
    }
    try out.write(try r.fmt(" break :_b " ++ shape ++ "; }}){s}\n    ", .{ x.out.items, try r.mark(r.tree.lastToken(n)) }));
    return out.out.items;
}
