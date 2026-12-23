//! Reads the statements of a function that waits. A statement with no wait is copied as written.
const std = @import("std");
const core = @import("lower.zig");
const reader = @import("reader.zig");
const Ast = std.zig.Ast;
const Node = Ast.Node.Index;
const Stmt = core.Stmt;
const Reader = reader.Reader;
const Error = reader.Error;
const Local = reader.Local;
const Dest = reader.Dest;

/// Takes the wait out of the expression that a statement evaluates first.
pub fn hoist(r: *Reader, root: Node) Error!*const Stmt {
    const skip = try r.make(.skip);
    const total = r.count_waits(r.tree.firstToken(root), r.tree.lastToken(root));
    if (total == 0) return skip;
    if (total > 1) return r.refuse(r.tree.firstToken(root), "one wait in a statement: give the first result a name");
    var n = root;
    while (!r.is_wait(n)) n = try runs_first(r, n);
    const op = try r.call_operand(n);
    const id: u32 = @intCast(r.waits.items.len);
    try r.decls.appendSlice(r.gpa, try r.fmt("    const _P{d} = {s};\n", .{ id, try r.typed("{s}", op) }));
    try r.waits.append(r.gpa, .{ .mark = try r.mark(r.tree.lastToken(n)) });
    var x = r.new_text();
    try x.write(try r.fmt("_f.w = .{{ .w{d} = ", .{id}));
    try r.copy_node(&x, op);
    try x.write(" };");
    try r.hoists.append(r.gpa, .{ .first = r.tree.firstToken(n), .last = r.tree.lastToken(n), .result = try r.fmt("_f.r.r{d}", .{id}) });
    return r.seq(try r.act(&x, false), try r.make(.{ .wait = id }));
}

/// The part of an expression that runs before the rest of it.
fn runs_first(r: *Reader, n: Node) Error!Node {
    const data = r.tree.nodeData(n);
    return switch (r.tree.nodeTag(n)) {
        .@"try", .bool_not, .negation => data.node,
        .@"return" => data.opt_node.unwrap().?,
        .grouped_expression, .field_access, .unwrap_optional => data.node_and_token[0],
        .@"catch", .@"orelse", .bool_and, .bool_or => data.node_and_node[0],
        .equal_equal, .bang_equal, .less_than, .greater_than, .less_or_equal, .greater_or_equal => data.node_and_node[0],
        .add, .sub, .mul, .div, .mod, .add_wrap, .sub_wrap, .mul_wrap => data.node_and_node[0],
        .assign => {
            const to, const value = data.node_and_node;
            const place = if (r.tree.nodeTag(to) == .field_access) r.tree.nodeData(to).node_and_token[0] else to;
            if (r.tree.nodeTag(place) != .identifier)
                return r.refuse(r.tree.firstToken(n), "Zig finds this place before the wait: give the result a name");
            return value;
        },
        // Zig reads the left side before the wait, and the machine after it. Nothing but the
        // handler changes a local, so there both give the same.
        .assign_add, .assign_sub, .assign_mul, .assign_add_wrap, .assign_sub_wrap, .assign_mul_wrap => {
            const to, const value = data.node_and_node;
            if (r.tree.nodeTag(to) != .identifier or r.find(r.tree.tokenSlice(r.tree.nodeMainToken(to))) == null)
                return r.refuse(r.tree.firstToken(n), "Zig reads this value before the wait: give the result a name");
            return value;
        },
        else => r.refuse(r.tree.firstToken(n), "the wait here is not what runs first: give its result a name"),
    };
}

pub fn block(r: *Reader, stmts: []const Node) Error!*const Stmt {
    const depth = r.locals.items.len;
    defer r.locals.shrinkRetainingCapacity(depth);
    return r.list(stmts);
}

pub fn list(r: *Reader, stmts: []const Node) Error!*const Stmt {
    if (stmts.len == 0) return r.make(.skip);
    const n = stmts[0];
    const data = r.tree.nodeData(n);
    switch (r.tree.nodeTag(n)) {
        .@"defer", .@"errdefer" => |tag| {
            const err_only = tag == .@"errdefer";
            const body = if (err_only) data.opt_token_and_node[1] else data.node;
            if (err_only and data.opt_token_and_node[0] != .none)
                return r.refuse(r.tree.firstToken(n), "errdefer with a capture is not supported yet");
            const loops = r.loops;
            r.loops = .empty;
            const d = try r.body_of(body);
            r.loops = loops;
            return r.make(.{ .scope = .{ .err_only = err_only, .d = d, .rest = try r.list(stmts[1..]) } });
        },
        else => {},
    }
    const first = try r.statement(n);
    return r.seq(first, try r.list(stmts[1..]));
}

/// A block's statements, or one statement.
pub fn body_of(r: *Reader, n: Node) Error!*const Stmt {
    var buffer: [2]Node = undefined;
    if (r.tree.blockStatements(&buffer, n)) |stmts| {
        if (r.tree.tokenTag(r.tree.firstToken(n)) == .identifier)
            return r.refuse(r.tree.firstToken(n), "a block with a label cannot hold a wait");
        return r.block(try r.gpa.dupe(Node, stmts));
    }
    return r.block(&.{n});
}

pub fn statement(r: *Reader, n: Node) Error!*const Stmt {
    if (r.tree.fullVarDecl(n)) |v| return r.local(n, v);
    if (r.is_plain(n)) return r.plain(n);
    if (r.tree.fullIf(n)) |i| return r.if_(i);
    if (r.tree.fullWhile(n)) |w| return r.while_(n, w);
    if (r.tree.fullFor(n)) |f| return r.for_(n, f);
    if (r.tree.fullSwitch(n)) |s| return r.switch_(s);
    var buffer: [2]Node = undefined;
    if (r.tree.blockStatements(&buffer, n) != null) return r.body_of(n);
    if (try r.handled(n, null)) |s| return s;
    const before = try r.hoist(n);
    return r.seq(before, try r.plain(n));
}

pub fn plain(r: *Reader, n: Node) Error!*const Stmt {
    const ends = switch (r.tree.nodeTag(n)) {
        .@"return", .@"break", .@"continue", .unreachable_literal => true,
        else => false,
    };
    var x = r.new_text();
    try r.copy_node(&x, n);
    const block_like = r.tree.fullIf(n) != null or r.tree.fullWhile(n) != null or r.tree.fullFor(n) != null or
        r.tree.fullSwitch(n) != null or is_block(r.tree.nodeTag(n));
    if (!block_like or r.tree.tokenTag(r.tree.lastToken(n) + 1) == .semicolon) try x.write(";");
    return r.act(&x, ends);
}

pub fn is_block(tag: Ast.Node.Tag) bool {
    return switch (tag) {
        .block_two, .block_two_semicolon, .block, .block_semicolon => true,
        else => false,
    };
}

pub fn local(r: *Reader, n: Node, v: Ast.full.VarDecl) Error!*const Stmt {
    if (v.comptime_token != null) return r.refuse(r.tree.firstToken(n), "a comptime local cannot live in a frame");
    const value = v.ast.init_node.unwrap().?;
    const name = r.tree.tokenSlice(v.ast.mut_token + 1);
    const is_var = r.tree.tokenTag(v.ast.mut_token) == .keyword_var;
    const ty = if (v.ast.type_node.unwrap()) |t| try r.type_text(t) else try r.typed("{s}", value);
    if (try r.handled(value, .{ .name = name, .is_var = is_var, .ty = ty })) |s| return s;
    const before = try r.hoist(value);
    var x = r.new_text();
    try r.copy_node(&x, value);
    const l = try r.bring(name, is_var, ty);
    try x.out.insertSlice(r.gpa, 0, try r.fmt("_f.{s} = ", .{l.field}));
    try x.write(";");
    return r.seq(before, try r.act(&x, false));
}

/// `a catch |e| { ... }` or `a orelse { ... }` whose block waits.
pub fn handled(r: *Reader, n: Node, dest: ?Dest) Error!?*const Stmt {
    const tag = r.tree.nodeTag(n);
    if (tag != .@"catch" and tag != .@"orelse") return null;
    const lhs, const rhs = r.tree.nodeData(n).node_and_node;
    if (!r.has_wait(rhs)) return null;
    var buffer: [2]Node = undefined;
    if (r.tree.blockStatements(&buffer, rhs) == null)
        return r.refuse(r.tree.firstToken(rhs), "put the wait after catch or orelse in a block");
    const before = try r.hoist(lhs);
    const flag = try r.declare("else", false, "bool");
    var x = r.new_text();
    try x.write("if (");
    try r.copy_node(&x, lhs);
    const depth = r.locals.items.len;
    var error_local: ?Local = null;
    if (tag == .@"catch" and r.tree.tokenTag(r.tree.nodeMainToken(n) + 1) == .pipe) {
        const ty = try r.typed("if ({s}) |_| unreachable else |_e| _e", lhs);
        error_local = try r.bring(r.tree.tokenSlice(r.tree.nodeMainToken(n) + 2), false, ty);
    }
    const other = try r.body_of(rhs);
    r.locals.shrinkRetainingCapacity(depth);
    if (dest) |d| {
        const l = try r.bring(d.name, d.is_var, d.ty);
        try x.write(try r.fmt(") |_v| {{ _f.{s} = _v; _f.{s} = false; }} else ", .{ l.field, flag.field }));
    } else try x.write(try r.fmt(") |_v| {{ _v; _f.{s} = false; }} else ", .{flag.field}));
    if (error_local) |e|
        try x.write(try r.fmt("|_v| {{ _f.{s} = _v; _f.{s} = true; }}", .{ e.field, flag.field }))
    else
        try x.write(try r.fmt("{s}{{ _f.{s} = true; }}", .{ if (tag == .@"catch") "|_| " else "", flag.field }));
    return try r.seq(before, try r.seq(try r.act(&x, false), try r.choose(flag, other, try r.make(.skip))));
}
