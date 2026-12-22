//! Reads a handler that waits into the core's `Stmt`, with the text of each act.
//! A text holds `\x01`, an exit's index in `Act.exits` and `\x02` where the machine jumps.
const std = @import("std");
const core = @import("lower.zig");
const Ast = std.zig.Ast;
const Node = Ast.Node.Index;
const Tok = Ast.TokenIndex;
const Stmt = core.Stmt;
const Exit = core.Exit;

pub const Error = std.mem.Allocator.Error || error{Refused};
pub const Act = struct { text: []const u8, ends: bool = false };
pub const Wait = struct { pending: []const u8 };
pub const Local = struct { name: []const u8, field: []const u8, is_var: bool, init: ?[]const u8 = null };
const Loop = struct { label: ?[]const u8 };
const Hoist = struct { first: Tok, last: Tok, field: u32 };

pub const Reader = struct {
    gpa: std.mem.Allocator,
    tree: *const Ast,
    path: []const u8,
    acts: std.ArrayList(Act) = .empty,
    waits: std.ArrayList(Wait) = .empty,
    locals: std.ArrayList(Local) = .empty,
    /// Declarations of types and of fields.
    decls: std.ArrayList(u8) = .empty,
    fields: std.ArrayList(u8) = .empty,
    hoists: std.ArrayList(Hoist) = .empty,
    loops: std.ArrayList(Loop) = .empty,
    has_error: bool = false,
    serial: u32 = 0,

    pub fn refuse(r: *Reader, tok: Tok, comptime why: []const u8) error{Refused} {
        const loc = r.tree.tokenLocation(0, tok);
        std.debug.print("{s}:{d}:{d}: error: {s}\n", .{ r.path, loc.line + 1, loc.column + 1, why });
        return error.Refused;
    }

    pub fn fmt(r: *Reader, comptime f: []const u8, args: anytype) ![]u8 {
        return std.fmt.allocPrint(r.gpa, f, args);
    }

    fn make(r: *Reader, s: Stmt) !*const Stmt {
        const p = try r.gpa.create(Stmt);
        p.* = s;
        return p;
    }

    pub fn seq(r: *Reader, a: *const Stmt, b: *const Stmt) !*const Stmt {
        if (a.* == .skip) return b;
        if (b.* == .skip) return a;
        return r.make(.{ .seq = .{ a, b } });
    }

    // ---- What the source holds ----

    fn inside(r: *Reader, n: Node, first: Tok, last: Tok) bool {
        return r.tree.firstToken(n) >= first and r.tree.lastToken(n) <= last;
    }

    fn is_wait(r: *Reader, n: Node) bool {
        var buffer: [1]Node = undefined;
        const call = r.tree.fullCall(&buffer, n) orelse return false;
        return std.mem.eql(u8, r.tree.getNodeSource(call.ast.fn_expr), "wait");
    }

    fn call_operand(r: *Reader, n: Node) Error!Node {
        var buffer: [1]Node = undefined;
        const call = r.tree.fullCall(&buffer, n).?;
        if (call.ast.params.len != 1) return r.refuse(r.tree.firstToken(n), "wait takes one thing to wait for");
        return call.ast.params[0];
    }

    /// The waits in a range of tokens, outermost ones only.
    pub fn count_waits(r: *Reader, first: Tok, last: Tok) u32 {
        var count: u32 = 0;
        for (0..r.tree.nodes.len) |i| {
            const n: Node = @enumFromInt(i);
            if (r.inside(n, first, last) and r.is_wait(n)) count += 1;
        }
        return count;
    }

    fn has_wait(r: *Reader, n: Node) bool {
        return r.count_waits(r.tree.firstToken(n), r.tree.lastToken(n)) > 0;
    }

    /// Whether a statement is copied as written. One with an errdefer is not: a jump out of a
    /// Zig block runs its defers and not its errdefers.
    fn is_plain(r: *Reader, n: Node) bool {
        if (r.has_wait(n)) return false;
        for (r.tree.firstToken(n)..r.tree.lastToken(n) + 1) |t|
            if (r.tree.tokenTag(@intCast(t)) == .keyword_errdefer) return false;
        return true;
    }

    // ---- Text ----

    fn find(r: *Reader, name: []const u8) ?Local {
        var i = r.locals.items.len;
        while (i > 0) {
            i -= 1;
            if (std.mem.eql(u8, r.locals.items[i].name, name)) return r.locals.items[i];
        }
        return null;
    }

    /// Whether an identifier names a value, and not a field, a label or an enum literal.
    fn names_value(r: *Reader, t: Tok) bool {
        const tag = Ast.tokenTag;
        if (tag(r.tree, t) != .identifier) return false;
        if (t > 0 and tag(r.tree, t - 1) == .period) return false;
        if (t > 1 and tag(r.tree, t - 1) == .colon) switch (tag(r.tree, t - 2)) {
            .keyword_break, .keyword_continue => return false,
            else => {},
        };
        if (tag(r.tree, t + 1) == .colon) switch (tag(r.tree, t + 2)) {
            .keyword_while, .keyword_for, .keyword_inline, .l_brace, .keyword_switch => return false,
            else => {},
        };
        return true;
    }

    const Mode = enum { code, infer };
    pub const Text = struct {
        r: *Reader,
        out: std.ArrayList(u8) = .empty,
        exits: std.ArrayList(Exit) = .empty,
        used: std.ArrayList(Local) = .empty,

        pub fn write(x: *Text, s: []const u8) !void {
            try x.out.appendSlice(x.r.gpa, s);
        }

        pub fn exit(x: *Text, e: Exit) !void {
            const i = for (x.exits.items, 0..) |y, i| {
                if (y.eql(e)) break i;
            } else x.exits.items.len;
            if (i == x.exits.items.len) try x.exits.append(x.r.gpa, e);
            try x.out.appendSlice(x.r.gpa, &.{ 1, @intCast(i + 32), 2 });
        }

        fn name(x: *Text, l: Local, mode: Mode) !void {
            if (mode == .code) return x.write(try x.r.fmt("_f.{s}", .{l.field}));
            for (x.used.items) |u| {
                if (std.mem.eql(u8, u.field, l.field)) break;
            } else try x.used.append(x.r.gpa, l);
            try x.write(l.name);
        }
    };

    pub fn new_text(r: *Reader) Text {
        return .{ .r = r };
    }

    fn loop_exit(r: *Reader, n: Node, first: Tok, last: Tok) Error!?Exit {
        const tag = r.tree.nodeTag(n);
        const data = r.tree.nodeData(n).opt_token_and_opt_node;
        const label = data[0].unwrap();
        const at = r.tree.firstToken(n);
        for (0..r.tree.nodes.len) |i| {
            const m: Node = @enumFromInt(i);
            if (!r.inside(m, first, last)) continue;
            const body, const own = if (r.tree.fullWhile(m)) |w| .{ w.ast.then_expr, w.label_token } else if (r.tree.fullFor(m)) |f| .{ f.ast.then_expr, f.label_token } else {
                const l = label orelse continue;
                if (r.tree.tokenTag(r.tree.firstToken(m)) == .identifier and r.tree.tokenTag(r.tree.firstToken(m) + 1) == .colon and
                    r.inside(n, r.tree.firstToken(m), r.tree.lastToken(m)) and
                    std.mem.eql(u8, r.tree.tokenSlice(r.tree.firstToken(m)), r.tree.tokenSlice(l))) return null;
                continue;
            };
            if (at < r.tree.firstToken(body) or at > r.tree.lastToken(body)) continue;
            const l = label orelse return null;
            if (own) |o| if (std.mem.eql(u8, r.tree.tokenSlice(o), r.tree.tokenSlice(l))) return null;
        }
        if (data[1] != .none) return r.refuse(at, "a value cannot leave a loop that waits: assign it, then break");
        var depth: u32 = 0;
        while (depth < r.loops.items.len) : (depth += 1) {
            const loop = r.loops.items[r.loops.items.len - 1 - depth];
            const l = label orelse break;
            if (loop.label) |o| if (std.mem.eql(u8, o, r.tree.tokenSlice(l))) break;
        } else return r.refuse(at, "no loop to leave here");
        return if (tag == .@"break") .{ .brk = depth } else .{ .cont = depth };
    }

    /// Copies tokens `first` to `last`, with the locals in the frame and each way out as a jump.
    pub fn copy(r: *Reader, x: *Text, first: Tok, last: Tok, mode: Mode) Error!void {
        const tree = r.tree;
        const count = last - first + 1;
        const before = try r.gpa.alloc(?[]const u8, count);
        const after = try r.gpa.alloc(std.ArrayList(Closer), count);
        const skip = try r.gpa.alloc(?[]const u8, count);
        const until = try r.gpa.alloc(Tok, count);
        @memset(before, null);
        @memset(after, .empty);
        @memset(skip, null);
        @memset(until, 0);
        for (0..tree.nodes.len) |i| {
            const n: Node = @enumFromInt(i);
            if (i == 0 or !r.inside(n, first, last)) continue;
            const a = tree.firstToken(n) - first;
            const b = tree.lastToken(n) - first;
            switch (tree.nodeTag(n)) {
                .@"try" => {
                    before[a] = "(";
                    r.has_error = true;
                    try after[b].append(r.gpa, .{ .start = a, .kind = if (mode == .code) .fail else .unreach });
                },
                .@"return" => if (mode == .infer) {
                    skip[a] = "unreachable";
                    until[a] = tree.lastToken(n);
                } else if (tree.nodeData(n).opt_node == .none) {
                    skip[a] = "\x03";
                    until[a] = first + a;
                } else {
                    before[a] = "\x04";
                    try after[b].append(r.gpa, .{ .start = a, .kind = .paren });
                },
                .@"break", .@"continue" => if (try r.loop_exit(n, first, last)) |e| {
                    skip[a] = if (mode == .infer) "unreachable" else switch (e) {
                        .brk => |d| try r.fmt("\x05{c}", .{@as(u8, @intCast(d + 32))}),
                        .cont => |d| try r.fmt("\x06{c}", .{@as(u8, @intCast(d + 32))}),
                        else => unreachable,
                    };
                    until[a] = tree.lastToken(n);
                },
                .fn_decl => return r.refuse(first + a, "a function inside a handler that waits is not supported"),
                else => {},
            }
            if (mode == .infer and r.is_wait(n)) {
                const op = try r.call_operand(n);
                var inner = r.new_text();
                inner.used = x.used;
                try r.copy(&inner, tree.firstToken(op), tree.lastToken(op), .infer);
                x.used = inner.used;
                skip[a] = try r.fmt("_s.value(@TypeOf({s}).WaitResult)", .{inner.out.items});
                until[a] = tree.lastToken(n);
            }
        }
        if (mode == .code) for (r.hoists.items) |h| if (h.first >= first and h.last <= last) {
            skip[h.first - first] = try r.fmt("_f.r.r{d}", .{h.field});
            until[h.first - first] = h.last;
        };
        var t = first;
        while (t <= last) {
            const i = t - first;
            if (before[i]) |s| if (s[0] == 4) try r.returns(x) else try x.write(s);
            if (skip[i]) |s| {
                switch (s[0]) {
                    3 => {
                        try x.write("{ _f.result = {}; continue :_sw ");
                        try x.exit(.{ .ret = false });
                        try x.write("; }");
                    },
                    5, 6 => {
                        try x.write("continue :_sw ");
                        try x.exit(if (s[0] == 5) .{ .brk = s[1] - 32 } else .{ .cont = s[1] - 32 });
                    },
                    else => try x.write(s),
                }
                t = until[i];
            } else if (before[i] != null and tree.tokenTag(t) != .identifier) {
                // The keyword of a try or a return: its text is above.
            } else if (tree.tokenTag(t) == .builtin and std.mem.eql(u8, tree.tokenSlice(t), "@This")) {
                return r.refuse(t, "@This() inside a handler that waits means the frame: name the type");
            } else if (r.names_value(t) and r.find(tree.tokenSlice(t)) != null) {
                try x.name(r.find(tree.tokenSlice(t)).?, mode);
            } else try x.write(tree.tokenSlice(t));
            const j = t - first;
            std.mem.sort(Closer, after[j].items, {}, Closer.later);
            for (after[j].items) |c| if (skip[i] == null or c.start < i) try r.close(x, c);
            if (t < last) {
                const end = tree.tokenStart(t) + tree.tokenSlice(t).len;
                try x.write(tree.source[end..tree.tokenStart(t + 1)]);
            }
            t += 1;
        }
    }

    const Closer = struct {
        start: Tok,
        kind: enum { fail, unreach, paren },
        fn later(_: void, a: Closer, b: Closer) bool {
            return a.start > b.start;
        }
    };

    fn returns(r: *Reader, x: *Text) !void {
        _ = r;
        try x.write("continue :_sw _f.wait_finish(");
        try x.exit(.{ .ret = false });
        try x.write(", ");
        try x.exit(.{ .ret = true });
        try x.write(", ");
    }

    fn close(r: *Reader, x: *Text, c: Closer) !void {
        switch (c.kind) {
            .paren => try x.write(")"),
            .unreach => try x.write(" catch unreachable)"),
            .fail => {
                r.serial += 1;
                try x.write(try r.fmt(" catch |_e{d}| {{ _f.result = _e{d}; continue :_sw ", .{ r.serial, r.serial }));
                try x.exit(.{ .ret = true });
                try x.write("; })");
            },
        }
    }

    pub fn copy_node(r: *Reader, x: *Text, n: Node) Error!void {
        return r.copy(x, r.tree.firstToken(n), r.tree.lastToken(n), .code);
    }

    /// An expression that has the type of `n`, for `@TypeOf`.
    fn typed(r: *Reader, comptime shape: []const u8, n: Node) Error![]const u8 {
        var x = r.new_text();
        try r.copy(&x, r.tree.firstToken(n), r.tree.lastToken(n), .infer);
        var out: std.ArrayList(u8) = .empty;
        try out.appendSlice(r.gpa, "@TypeOf(_b: {");
        for (x.used.items) |u| {
            try out.appendSlice(r.gpa, try r.fmt(" {s} {s} = _s.value(_T_{s});", .{ if (u.is_var) "var" else "const", u.name, u.field }));
            if (u.is_var) try out.appendSlice(r.gpa, try r.fmt(" _ = &{s};", .{u.name}));
        }
        try out.appendSlice(r.gpa, try r.fmt(" break :_b " ++ shape ++ "; }})", .{x.out.items}));
        return out.items;
    }

    // ---- Locals and acts ----

    pub fn declare(r: *Reader, name: []const u8, is_var: bool, ty: []const u8) !Local {
        r.serial += 1;
        const l: Local = .{ .name = name, .field = try r.fmt("{s}_{d}", .{ name, r.serial }), .is_var = is_var };
        try r.decls.appendSlice(r.gpa, try r.fmt("    const _T_{s} = _s.Kept({s}, \"{s}\");\n", .{ l.field, ty, name }));
        try r.fields.appendSlice(r.gpa, try r.fmt("    {s}: _T_{s} = undefined,\n", .{ l.field, l.field }));
        return l;
    }

    fn bring(r: *Reader, name: []const u8, is_var: bool, ty: []const u8) !Local {
        const l = try r.declare(name, is_var, ty);
        try r.locals.append(r.gpa, l);
        return l;
    }

    pub fn act(r: *Reader, x: *Text, ends: bool) !*const Stmt {
        try r.acts.append(r.gpa, .{ .text = x.out.items, .ends = ends });
        // The text's marks count exits from its own list, so `next` goes last when it is there.
        if (!ends or x.exits.items.len == 0) {
            for (x.exits.items) |e| std.debug.assert(e != .next);
            try x.exits.append(r.gpa, .next);
        }
        return r.make(.{ .act = .{ .id = @intCast(r.acts.items.len - 1), .exits = x.exits.items } });
    }

    /// Takes the wait out of the expression that a statement evaluates first.
    fn hoist(r: *Reader, root: Node) Error!*const Stmt {
        const skip = try r.make(.skip);
        const total = r.count_waits(r.tree.firstToken(root), r.tree.lastToken(root));
        if (total == 0) return skip;
        if (total > 1) return r.refuse(r.tree.firstToken(root), "one wait in a statement: give the first result a name");
        var n = root;
        while (!r.is_wait(n)) n = switch (r.tree.nodeTag(n)) {
            .@"try", .bool_not, .negation => r.tree.nodeData(n).node,
            .@"catch", .@"orelse" => r.tree.nodeData(n).node_and_node[0],
            .@"return" => r.tree.nodeData(n).opt_node.unwrap().?,
            .grouped_expression, .field_access, .unwrap_optional => r.tree.nodeData(n).node_and_token[0],
            .equal_equal, .bang_equal, .less_than, .greater_than, .less_or_equal, .greater_or_equal, .bool_and, .bool_or => r.tree.nodeData(n).node_and_node[0],
            .assign, .assign_add, .assign_sub => r.tree.nodeData(n).node_and_node[1],
            else => return r.refuse(r.tree.firstToken(n), "the wait here is not what runs first: give its result a name"),
        };
        const op = try r.call_operand(n);
        const id: u32 = @intCast(r.waits.items.len);
        const ty = try r.typed("{s}", op);
        try r.waits.append(r.gpa, .{ .pending = ty });
        var x = r.new_text();
        try x.write(try r.fmt("_f.w = .{{ .w{d} = ", .{id}));
        try r.copy_node(&x, op);
        try x.write(" };");
        try r.hoists.append(r.gpa, .{ .first = r.tree.firstToken(n), .last = r.tree.lastToken(n), .field = id });
        return r.seq(try r.act(&x, false), try r.make(.{ .wait = id }));
    }

    // ---- Statements ----

    pub fn block(r: *Reader, stmts: []const Node) Error!*const Stmt {
        const depth = r.locals.items.len;
        defer r.locals.shrinkRetainingCapacity(depth);
        return r.list(stmts);
    }

    fn list(r: *Reader, stmts: []const Node) Error!*const Stmt {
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
    fn body_of(r: *Reader, n: Node) Error!*const Stmt {
        var buffer: [2]Node = undefined;
        if (r.tree.blockStatements(&buffer, n)) |stmts| {
            if (r.tree.tokenTag(r.tree.firstToken(n)) == .identifier)
                return r.refuse(r.tree.firstToken(n), "a block with a label cannot hold a wait");
            return r.block(try r.gpa.dupe(Node, stmts));
        }
        return r.block(&.{n});
    }

    fn statement(r: *Reader, n: Node) Error!*const Stmt {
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

    fn plain(r: *Reader, n: Node) Error!*const Stmt {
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

    fn is_block(tag: Ast.Node.Tag) bool {
        return switch (tag) {
            .block_two, .block_two_semicolon, .block, .block_semicolon => true,
            else => false,
        };
    }

    fn local(r: *Reader, n: Node, v: Ast.full.VarDecl) Error!*const Stmt {
        if (v.comptime_token != null) return r.refuse(r.tree.firstToken(n), "a comptime local cannot live in a frame");
        const value = v.ast.init_node.unwrap().?;
        const name = r.tree.tokenSlice(v.ast.mut_token + 1);
        const is_var = r.tree.tokenTag(v.ast.mut_token) == .keyword_var;
        const ty = if (v.ast.type_node.unwrap()) |t| r.tree.getNodeSource(t) else try r.typed("{s}", value);
        if (try r.handled(value, .{ .name = name, .is_var = is_var, .ty = ty })) |s| return s;
        const before = try r.hoist(value);
        var x = r.new_text();
        try r.copy_node(&x, value);
        const l = try r.bring(name, is_var, ty);
        x.out.items = try r.fmt("_f.{s} = {s};", .{ l.field, x.out.items });
        return r.seq(before, try r.act(&x, false));
    }

    const Dest = struct { name: []const u8, is_var: bool, ty: []const u8 };

    /// `a catch |e| { ... }` or `a orelse { ... }` whose block waits.
    fn handled(r: *Reader, n: Node, dest: ?Dest) Error!?*const Stmt {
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

    fn choose(r: *Reader, flag: Local, yes: *const Stmt, no: *const Stmt) !*const Stmt {
        try r.acts.append(r.gpa, .{ .text = try r.fmt("_f.{s}", .{flag.field}) });
        return r.make(.{ .ite = .{ .c = @intCast(r.acts.items.len - 1), .yes = yes, .no = no } });
    }

    fn if_(r: *Reader, i: Ast.full.If) Error!*const Stmt {
        const before = try r.hoist(i.ast.cond_expr);
        const flag = try r.declare("then", false, "bool");
        var x = r.new_text();
        try x.write("if (");
        try r.copy_node(&x, i.ast.cond_expr);
        try x.write(")");
        const depth = r.locals.items.len;
        const store = try r.capture(i.payload_token, "if ({s}) |_v| _v else " ++ "unreachable", i.ast.cond_expr, i.error_token != null);
        try x.write(try r.fmt(" {s}{{ {s}_f.{s} = true; }} else ", .{ store.bar, store.text, flag.field }));
        const yes = try r.body_of(i.ast.then_expr);
        r.locals.shrinkRetainingCapacity(depth);
        var bar: []const u8 = "";
        var text: []const u8 = "";
        if (i.error_token) |t| {
            bar = "|_| ";
            if (!std.mem.eql(u8, r.tree.tokenSlice(t), "_")) {
                const l = try r.bring(r.tree.tokenSlice(t), false, try r.typed("if ({s}) |_| unreachable else |_e| _e", i.ast.cond_expr));
                bar = "|_v| ";
                text = try r.fmt("_f.{s} = _v; ", .{l.field});
            }
        }
        try x.write(try r.fmt("{s}{{ {s}_f.{s} = false; }}", .{ bar, text, flag.field }));
        const no = if (i.ast.else_expr.unwrap()) |e| try r.body_of(e) else try r.make(.skip);
        r.locals.shrinkRetainingCapacity(depth);
        return r.seq(before, try r.seq(try r.act(&x, false), try r.choose(flag, yes, no)));
    }

    const Store = struct { bar: []const u8 = "", text: []const u8 = "" };

    fn capture(r: *Reader, payload: ?Tok, comptime shape: []const u8, from: Node, is_error: bool) Error!Store {
        const t = payload orelse return .{};
        if (r.tree.tokenTag(t) == .asterisk) return r.refuse(t, "a capture by pointer cannot live across a wait here");
        if (std.mem.eql(u8, r.tree.tokenSlice(t), "_")) return .{ .bar = "|_| " };
        const ty = if (is_error) try r.typed("if ({s}) |_v| _v else |_| unreachable", from) else try r.typed(shape, from);
        const l = try r.bring(r.tree.tokenSlice(t), false, ty);
        return .{ .bar = "|_v| ", .text = try r.fmt("_f.{s} = _v; ", .{l.field}) };
    }

    fn enter(r: *Reader, label: ?Tok) !void {
        try r.loops.append(r.gpa, .{ .label = if (label) |t| r.tree.tokenSlice(t) else null });
    }

    fn while_(r: *Reader, n: Node, w: Ast.full.While) Error!*const Stmt {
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

    fn for_(r: *Reader, n: Node, f: Ast.full.For) Error!*const Stmt {
        if (f.ast.else_expr != .none or f.inline_token != null)
            return r.refuse(r.tree.firstToken(n), "a loop that waits cannot be inline or have an else");
        const depth = r.locals.items.len;
        defer r.locals.shrinkRetainingCapacity(depth);
        const index = try r.declare("index", true, "usize");
        var start = r.new_text();
        try start.write(try r.fmt("_f.{s} = 0;", .{index.field}));
        var step = r.new_text();
        try step.write(try r.fmt("_f.{s} += 1;", .{index.field}));
        var x = r.new_text();
        var stores = r.new_text();
        var length: ?[]const u8 = null;
        var t = f.payload_token;
        var brought: std.ArrayList(Local) = .empty;
        for (f.ast.inputs) |input| {
            const by_pointer = r.tree.tokenTag(t) == .asterisk;
            if (by_pointer) t += 1;
            const name = r.tree.tokenSlice(t);
            t += 2;
            const is_range = r.tree.nodeTag(input) == .for_range;
            const from = if (is_range) r.tree.nodeData(input).node_and_opt_node[0] else input;
            const kept = try r.declare("in", false, if (is_range) "usize" else try r.typed("{s}", from));
            try start.write(try r.fmt(" _f.{s} = ", .{kept.field}));
            try r.copy_node(&start, from);
            try start.write(";");
            if (is_range) {
                if (r.tree.nodeData(input).node_and_opt_node[1].unwrap()) |end| {
                    const last = try r.declare("end", false, "usize");
                    try start.write(try r.fmt(" _f.{s} = ", .{last.field}));
                    try r.copy_node(&start, end);
                    try start.write(";");
                    length = length orelse try r.fmt("_f.{s} - _f.{s}", .{ last.field, kept.field });
                }
            } else length = length orelse try r.fmt("_f.{s}.len", .{kept.field});
            if (std.mem.eql(u8, name, "_")) continue;
            const ty = if (is_range) "usize" else try r.fmt("@TypeOf({s}_s.value(_T_{s})[0])", .{ if (by_pointer) "&" else "", kept.field });
            const l = try r.declare(name, false, ty);
            try brought.append(r.gpa, l);
            try stores.write(if (is_range)
                try r.fmt(" _f.{s} = _f.{s} + _f.{s};", .{ l.field, kept.field, index.field })
            else
                try r.fmt(" _f.{s} = {s}_f.{s}[_f.{s}];", .{ l.field, if (by_pointer) "&" else "", kept.field, index.field }));
        }
        try r.locals.appendSlice(r.gpa, brought.items);
        try x.write(try r.fmt("if (_f.{s} >= {s}) continue :_sw ", .{ index.field, length orelse return r.refuse(r.tree.firstToken(n), "a for loop needs an end") }));
        try x.exit(.{ .brk = 0 });
        try x.write(";");
        try x.write(stores.out.items);
        const begin = try r.act(&start, false);
        try r.enter(f.label_token);
        defer _ = r.loops.pop();
        const body = try r.seq(try r.act(&x, false), try r.body_of(f.ast.then_expr));
        return r.seq(begin, try r.make(.{ .loop = .{ .body = body, .post = try r.act(&step, false) } }));
    }

    fn switch_(r: *Reader, s: Ast.full.Switch) Error!*const Stmt {
        const before = try r.hoist(s.ast.condition);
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
            arm.* = try r.body_of(c.ast.target_expr);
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

    fn case_type(r: *Reader, s: Ast.full.Switch, which: usize) Error![]const u8 {
        const whole = try r.typed("switch ({s}) {{\x07}}", s.ast.condition);
        var cases: std.ArrayList(u8) = .empty;
        for (s.ast.cases, 0..) |node, i| {
            const c = r.tree.fullSwitchCase(node).?;
            const items = r.tree.source[r.tree.tokenStart(r.tree.firstToken(node))..r.tree.tokenStart(c.ast.arrow_token)];
            try cases.appendSlice(r.gpa, try r.fmt(" {s}=> {s},", .{ items, if (i == which) "|_v| _v" else "unreachable" }));
        }
        return std.mem.replaceOwned(u8, r.gpa, whole, "\x07", cases.items);
    }
};
