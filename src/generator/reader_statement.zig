//! Reads the statements of a function that waits. A statement with no wait is copied as written.
const std = @import("std");
const core = @import("lower.zig");
const reader = @import("reader.zig");
const reader_assign = @import("reader_assign.zig");
const reader_flow = @import("reader_flow.zig");
const Ast = std.zig.Ast;
const Node = Ast.Node.Index;
const Stmt = core.Stmt;
const Reader = reader.Reader;
const Error = reader.Error;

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
            const loops = r.loops;
            r.loops = .empty;
            const d = try cleanup(r, if (err_only) data.opt_token_and_node[0].unwrap() else null, body);
            r.loops = loops;
            return r.make(.{ .scope = .{ .err_only = err_only, .d = d, .rest = try r.list(stmts[1..]) } });
        },
        else => {},
    }
    const first = try r.statement(n);
    return r.seq(first, try r.list(stmts[1..]));
}

/// What a `defer` or an `errdefer` runs. The frame holds the error when an `errdefer` starts.
fn cleanup(r: *Reader, capture: ?Ast.TokenIndex, body: Node) Error!*const Stmt {
    const t = capture orelse return r.body_of(body);
    const depth = r.locals.items.len;
    defer r.locals.shrinkRetainingCapacity(depth);
    const l = try r.bring(r.tree.tokenSlice(t), false, "@typeInfo(WaitResult).error_union.error_set");
    var x = r.new_text();
    x.last = t;
    try x.write(try r.fmt("_f.{s} = if (_f.result) |_| unreachable else |_e| _e;", .{l.field}));
    return r.seq(try r.act(&x, false), try r.body_of(body));
}

/// A block's statements, or one statement.
pub fn body_of(r: *Reader, n: Node) Error!*const Stmt {
    var buffer: [2]Node = undefined;
    if (r.tree.blockStatements(&buffer, n)) |stmts| {
        if (reader_flow.is_labeled(r, n)) return if (r.is_plain(n)) r.plain(n) else r.flow(n, null);
        return r.block(try r.gpa.dupe(Node, stmts));
    }
    return r.block(&.{n});
}

pub fn statement(r: *Reader, n: Node) Error!*const Stmt {
    if (r.tree.fullVarDecl(n)) |v| return r.local(n, v);
    if (declares_several(r, n) or (r.tree.nodeTag(n) == .assign_destructure and r.has_wait(n)))
        return r.refuse(r.tree.firstToken(n), "several names on the left side are not supported here: give the value one name");
    if (r.is_plain(n)) return r.plain(n);
    if (reader_flow.is_choice(r, n)) return r.flow(n, null);
    var buffer: [2]Node = undefined;
    if (r.tree.blockStatements(&buffer, n) != null) return r.body_of(n);
    if (r.is_flow(n, .{})) return r.flow(n, null);
    if (reader_assign.operator(r, n)) |o| return reader_assign.assign(r, n, o);
    return r.seq(try r.prepare(n, .{}), try r.plain(n));
}

/// Whether `n` is `const a, const b = ...`, whose names a later piece could not reach.
fn declares_several(r: *Reader, n: Node) bool {
    if (r.tree.nodeTag(n) != .assign_destructure) return false;
    for (r.tree.assignDestructure(n).ast.variables) |v| if (r.tree.fullVarDecl(v) != null) return true;
    return false;
}

/// Whether nothing runs after `n`.
pub fn is_exit(r: *Reader, n: Node) bool {
    return switch (r.tree.nodeTag(n)) {
        .@"return", .@"break", .@"continue" => true,
        else => ends_program(r, n),
    };
}

fn ends_program(r: *Reader, n: Node) bool {
    if (r.tree.nodeTag(n) == .unreachable_literal) return true;
    const name = r.tree.tokenSlice(r.tree.firstToken(n));
    return std.mem.eql(u8, name, "@panic") or std.mem.eql(u8, name, "@trap");
}

pub fn plain(r: *Reader, n: Node) Error!*const Stmt {
    var x = r.new_text();
    // Zig refuses a jump after code that never ends, and each piece ends with a jump.
    if (ends_program(r, n)) try x.write("if (true) ");
    try r.copy_node(&x, n);
    const block_like = r.tree.fullIf(n) != null or r.tree.fullWhile(n) != null or r.tree.fullFor(n) != null or
        r.tree.fullSwitch(n) != null or is_block(r.tree.nodeTag(n));
    if (!block_like or r.tree.tokenTag(r.tree.lastToken(n) + 1) == .semicolon) try x.write(";");
    return r.act(&x, r.is_exit(n) and !ends_program(r, n));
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
    const l = try r.declare(name, is_var, ty);
    const steps = try r.into(value, l);
    try r.locals.append(r.gpa, l);
    return steps;
}
