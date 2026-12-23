//! Reads an `if`, a `switch` and the blocks after `catch` and `orelse` that wait.
const std = @import("std");
const core = @import("lower.zig");
const reader = @import("reader.zig");
const Ast = std.zig.Ast;
const Node = Ast.Node.Index;
const Tok = Ast.TokenIndex;
const Stmt = core.Stmt;
const Reader = reader.Reader;
const Error = reader.Error;
const Local = reader.Local;
const Store = reader.Store;

pub fn choose(r: *Reader, flag: Local, yes: *const Stmt, no: *const Stmt) !*const Stmt {
    try r.acts.append(r.gpa, .{ .text = try r.fmt("_f.{s}", .{flag.field}) });
    return r.make(.{ .ite = .{ .c = @intCast(r.acts.items.len - 1), .yes = yes, .no = no } });
}

pub fn if_(r: *Reader, i: Ast.full.If, dest: ?Local) Error!*const Stmt {
    const before = try r.prepare(i.ast.cond_expr, .{});
    const flag = try r.declare("then", false, "bool");
    var x = r.new_text();
    try x.write("if (");
    try r.copy_node(&x, i.ast.cond_expr);
    try x.write(")");
    const depth = r.locals.items.len;
    const store = try r.capture(i.payload_token, "if ({s}) |_v| _v else " ++ "unreachable", i.ast.cond_expr, i.error_token != null);
    try x.write(try r.fmt(" {s}{{ {s}_f.{s} = true; }} else ", .{ store.bar, store.text, flag.field }));
    const yes = try r.into(i.ast.then_expr, dest);
    r.locals.shrinkRetainingCapacity(depth);
    const other = try r.error_capture(i.error_token, i.ast.cond_expr);
    try x.write(try r.fmt("{s}{{ {s}_f.{s} = false; }}", .{ other.bar, other.text, flag.field }));
    const no = if (i.ast.else_expr.unwrap()) |e| try r.into(e, dest) else try r.make(.skip);
    r.locals.shrinkRetainingCapacity(depth);
    return r.seq(before, try r.seq(try r.act(&x, false), try r.choose(flag, yes, no)));
}

/// How the `else` of a condition takes the error, as in `else |err|`.
pub fn error_capture(r: *Reader, token: ?Tok, from: Node) Error!Store {
    const t = token orelse return .{};
    const name = r.tree.tokenSlice(t);
    if (std.mem.eql(u8, name, "_")) return .{ .bar = "|_| " };
    const l = try r.bring(name, false, try r.typed("if ({s}) |_| unreachable else |_e| _e", from));
    return .{ .bar = "|_v| ", .text = try r.fmt("_f.{s} = _v; ", .{l.field}) };
}

pub fn capture(r: *Reader, payload: ?Tok, comptime shape: []const u8, from: Node, is_error: bool) Error!Store {
    const t = payload orelse return .{};
    if (r.tree.tokenTag(t) == .asterisk) return r.refuse(t, "a capture by pointer cannot live across a wait here");
    if (std.mem.eql(u8, r.tree.tokenSlice(t), "_")) return .{ .bar = "|_| " };
    const ty = if (is_error) try r.typed("if ({s}) |_v| _v else |_| unreachable", from) else try r.typed(shape, from);
    const l = try r.bring(r.tree.tokenSlice(t), false, ty);
    return .{ .bar = "|_v| ", .text = try r.fmt("_f.{s} = _v; ", .{l.field}) };
}

pub fn switch_(r: *Reader, s: Ast.full.Switch, dest: ?Local) Error!*const Stmt {
    if (s.label_token) |t| return r.refuse(t, "a switch with a label cannot hold a wait");
    const before = try r.prepare(s.ast.condition, .{});
    const which = try r.declare("case", false, "u16");
    var x = r.new_text();
    try x.write("switch (");
    try r.copy_node(&x, s.ast.condition);
    try x.write(") {");
    const arms = try r.gpa.alloc(*const Stmt, s.ast.cases.len);
    const depth = r.locals.items.len;
    for (s.ast.cases, arms, 0..) |node, *arm, i| {
        const c = r.tree.fullSwitchCase(node).?;
        if (c.inline_token != null) return r.refuse(c.inline_token.?, "an inline case cannot wait");
        const items = r.tree.source[r.tree.tokenStart(r.tree.firstToken(node))..r.tree.tokenStart(c.ast.arrow_token)];
        var store: Store = .{};
        if (c.payload_token) |t| {
            if (r.tree.tokenTag(t) == .asterisk or r.tree.tokenTag(t + 1) == .comma) return r.refuse(t, "this capture cannot live across a wait");
            const ty = try r.case_type(s, i);
            const l = try r.bring(r.tree.tokenSlice(t), false, ty);
            store = .{ .bar = "|_v| ", .text = try r.fmt("_f.{s} = _v; ", .{l.field}) };
        }
        try x.write(try r.fmt(" {s}=> {s}{{ {s}_f.{s} = {d}; }},", .{ items, store.bar, store.text, which.field, i }));
        arm.* = try r.into(c.ast.target_expr, dest);
        r.locals.shrinkRetainingCapacity(depth);
    }
    try x.write(" }");
    var rest = arms[arms.len - 1];
    var i = arms.len - 1;
    while (i > 0) {
        i -= 1;
        try r.acts.append(r.gpa, .{ .text = try r.fmt("_f.{s} == {d}", .{ which.field, i }) });
        rest = try r.make(.{ .ite = .{ .c = @intCast(r.acts.items.len - 1), .yes = arms[i], .no = rest } });
    }
    return r.seq(before, try r.seq(try r.act(&x, false), rest));
}

pub fn case_type(r: *Reader, s: Ast.full.Switch, which: usize) Error![]const u8 {
    const whole = try r.typed("switch (_s.value(@TypeOf({s}))) {{\x07}}", s.ast.condition);
    var cases: std.ArrayList(u8) = .empty;
    for (s.ast.cases, 0..) |node, i| {
        const c = r.tree.fullSwitchCase(node).?;
        const items = r.tree.source[r.tree.tokenStart(r.tree.firstToken(node))..r.tree.tokenStart(c.ast.arrow_token)];
        try cases.appendSlice(r.gpa, try r.fmt(" {s}=> {s},", .{ items, if (i == which) "|_v| _v" else "unreachable" }));
    }
    return std.mem.replaceOwned(u8, r.gpa, whole, "\x07", cases.items);
}
