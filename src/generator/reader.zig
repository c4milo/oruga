//! What the generator knows while it reads one function: the acts, the waits and the locals so
//! far. The `reader_*.zig` files hold the calls that read text, statements, branches and loops.
const std = @import("std");
const core = @import("lower.zig");
const reader_flow = @import("reader_flow.zig");
const reader_pointer = @import("reader_pointer.zig");
const reader_text = @import("reader_text.zig");
const reader_value = @import("reader_value.zig");
const source_lines = @import("source_lines.zig");
const reader_statement = @import("reader_statement.zig");
const reader_branch = @import("reader_branch.zig");
const reader_loop = @import("reader_loop.zig");
const Ast = std.zig.Ast;
const Node = Ast.Node.Index;
const Tok = Ast.TokenIndex;
const Stmt = core.Stmt;
const Exit = core.Exit;
pub const Text = reader_text.Text;
pub const Want = reader_value.Want;

pub const Error = std.mem.Allocator.Error || error{Refused};
pub const Act = struct { text: []const u8, ends: bool = false };
/// The comment that names the line of a wait.
pub const Wait = struct { mark: []const u8 };
pub const Local = struct { name: []const u8, field: []const u8, is_var: bool };
/// How a branch takes its capture, and the text that keeps it.
pub const Store = struct { bar: []const u8 = "", text: []const u8 = "" };
/// What a `break` or a `continue` can leave. `dest` takes the value of a `break`.
const Loop = struct {
    label: ?[]const u8,
    dest: ?Local = null,
    /// A loop of Zig, and not a block with a label or the `else` of a loop.
    is_loop: bool = true,
};
/// An expression that steps before its statement evaluated, and where its value is.
const Hoist = struct {
    first: Tok,
    last: Tok,
    result: []const u8,
    /// Whether the value stays there. The result of a wait stays only until the next wait.
    is_kept: bool,
};

/// Whether `n` is a call of `await`.
pub fn is_wait_of(tree: *const Ast, n: Node) bool {
    var buffer: [1]Node = undefined;
    const call = tree.fullCall(&buffer, n) orelse return false;
    return std.mem.eql(u8, tree.getNodeSource(call.ast.fn_expr), "await");
}

pub const Reader = struct {
    gpa: std.mem.Allocator,
    tree: *const Ast,
    path: []const u8,
    /// The first token of each wait of the file, in order.
    wait_tokens: []const Tok,
    line_ends: []const u32,
    /// The nodes of the function: the parser gives them numbers in a row.
    nodes: struct { first: u32, end: u32 },
    acts: std.ArrayList(Act) = .empty,
    waits: std.ArrayList(Wait) = .empty,
    locals: std.ArrayList(Local) = .empty,
    /// Declarations of types and of fields.
    decls: std.ArrayList(u8) = .empty,
    fields: std.ArrayList(u8) = .empty,
    hoists: std.ArrayList(Hoist) = .empty,
    loops: std.ArrayList(Loop) = .empty,
    serial: u32 = 0,

    pub const copy = reader_text.copy;
    pub const copy_node = reader_text.copy_node;
    pub const typed = reader_text.typed;
    pub const type_text = reader_text.type_text;
    pub const mark = source_lines.mark;
    pub const new_text = reader_text.new_text;
    pub const prepare = reader_value.prepare;
    pub const keep_place = reader_value.keep_place;
    pub const block = reader_statement.block;
    pub const list = reader_statement.list;
    pub const body_of = reader_statement.body_of;
    pub const statement = reader_statement.statement;
    pub const plain = reader_statement.plain;
    pub const local = reader_statement.local;
    pub const is_exit = reader_statement.is_exit;
    pub const is_flow = reader_flow.is_flow;
    pub const flow = reader_flow.flow;
    pub const into = reader_flow.into;
    pub const leave = reader_flow.leave;
    pub const choose = reader_branch.choose;
    pub const if_ = reader_branch.if_;
    pub const capture = reader_branch.capture;
    pub const error_capture = reader_branch.error_capture;
    pub const switch_ = reader_branch.switch_;
    pub const case_type = reader_branch.case_type;
    pub const while_ = reader_loop.while_;
    pub const for_ = reader_loop.for_;

    pub fn refuse(r: *Reader, tok: Tok, comptime why: []const u8) error{Refused} {
        const loc = r.tree.tokenLocation(0, tok);
        std.debug.print("{s}:{d}:{d}: error: {s}\n", .{ r.path, loc.line + 1, loc.column + 1, why });
        return error.Refused;
    }

    pub fn fmt(r: *Reader, comptime f: []const u8, args: anytype) ![]u8 {
        return std.fmt.allocPrint(r.gpa, f, args);
    }

    pub fn make(r: *Reader, s: Stmt) !*const Stmt {
        const p = try r.gpa.create(Stmt);
        p.* = s;
        return p;
    }

    pub fn seq(r: *Reader, a: *const Stmt, b: *const Stmt) !*const Stmt {
        if (a.* == .skip) return b;
        if (b.* == .skip) return a;
        return r.make(.{ .seq = .{ a, b } });
    }

    pub fn inside(r: *Reader, n: Node, first: Tok, last: Tok) bool {
        return r.tree.firstToken(n) >= first and r.tree.lastToken(n) <= last;
    }

    fn order_tokens(wanted: Tok, t: Tok) std.math.Order {
        return std.math.order(wanted, t);
    }

    pub fn is_wait(r: *Reader, n: Node) bool {
        return is_wait_of(r.tree, n);
    }

    pub fn call_operand(r: *Reader, n: Node) Error!Node {
        var buffer: [1]Node = undefined;
        const call = r.tree.fullCall(&buffer, n).?;
        if (call.ast.params.len != 1) return r.refuse(r.tree.firstToken(n), "await takes one thing to wait for");
        return call.ast.params[0];
    }

    pub fn has_wait(r: *Reader, n: Node) bool {
        const last = r.tree.lastToken(n);
        const at = std.sort.lowerBound(Tok, r.wait_tokens, r.tree.firstToken(n), order_tokens);
        return at < r.wait_tokens.len and r.wait_tokens[at] <= last;
    }

    /// Whether a statement is copied as written. One with an errdefer is not: a jump out of a
    /// Zig block runs its defers and not its errdefers.
    pub fn is_plain(r: *Reader, n: Node) bool {
        if (r.has_wait(n)) return false;
        for (r.tree.firstToken(n)..r.tree.lastToken(n) + 1) |t|
            if (r.tree.tokenTag(@intCast(t)) == .keyword_errdefer) return false;
        return !reader_pointer.stores_temporary(r, n);
    }

    pub fn find(r: *Reader, name: []const u8) ?Local {
        var i = r.locals.items.len;
        while (i > 0) {
            i -= 1;
            if (std.mem.eql(u8, r.locals.items[i].name, name)) return r.locals.items[i];
        }
        return null;
    }

    pub fn declare(r: *Reader, name: []const u8, is_var: bool, ty: []const u8) !Local {
        r.serial += 1;
        const l: Local = .{ .name = name, .field = try r.fmt("{s}_{d}", .{ name, r.serial }), .is_var = is_var };
        try r.decls.appendSlice(r.gpa, try r.fmt("    const _T_{s} = _s.Kept({s}, \"{s}\");\n", .{ l.field, ty, name }));
        try r.fields.appendSlice(r.gpa, try r.fmt("    {s}: _T_{s} = undefined,\n", .{ l.field, l.field }));
        return l;
    }

    /// Declares a place for a value that may be a type, which `_S_<field>` then says.
    pub fn declare_saved(r: *Reader, name: []const u8, ty: []const u8, can_be_static: bool) !Local {
        if (!can_be_static) return r.declare(name, false, ty);
        r.serial += 1;
        const l: Local = .{ .name = name, .field = try r.fmt("{s}_{d}", .{ name, r.serial }), .is_var = false };
        try r.decls.appendSlice(r.gpa, try r.fmt("    const _T_{s} = {s};\n    const _S_{s} = _s.is_static(_T_{s});\n", .{ l.field, ty, l.field, l.field }));
        try r.fields.appendSlice(r.gpa, try r.fmt("    {s}: (if (_S_{s}) void else _T_{s}) = undefined,\n", .{ l.field, l.field, l.field }));
        return l;
    }

    /// Makes each later copy of `n` write `result` in its place.
    pub fn replace(r: *Reader, n: Node, result: []const u8) !void {
        try r.hoists.append(r.gpa, .{ .first = r.tree.firstToken(n), .last = r.tree.lastToken(n), .result = result, .is_kept = false });
    }

    pub fn replace_kept(r: *Reader, n: Node, result: []const u8) !void {
        try r.replace(n, result);
        r.hoists.items[r.hoists.items.len - 1].is_kept = true;
    }

    fn hoist_of(r: *Reader, n: Node) ?Hoist {
        var i = r.hoists.items.len;
        while (i > 0) {
            i -= 1;
            const h = r.hoists.items[i];
            if (h.first == r.tree.firstToken(n) and h.last == r.tree.lastToken(n)) return h;
        }
        return null;
    }

    pub fn is_replaced(r: *Reader, n: Node) bool {
        return r.hoist_of(n) != null;
    }

    pub fn is_kept(r: *Reader, n: Node) bool {
        return if (r.hoist_of(n)) |h| h.is_kept else false;
    }

    pub fn bring(r: *Reader, name: []const u8, is_var: bool, ty: []const u8) !Local {
        const l = try r.declare(name, is_var, ty);
        try r.locals.append(r.gpa, l);
        return l;
    }

    pub fn act(r: *Reader, x: *Text, ends: bool) !*const Stmt {
        if (x.last) |t| try x.write(try r.mark(t));
        try r.acts.append(r.gpa, .{ .text = x.out.items, .ends = ends });
        // The text's marks count exits from its own list, so `next` goes last when it is there.
        if (!ends or x.exits.items.len == 0) {
            for (x.exits.items) |e| std.debug.assert(e != .next);
            try x.exits.append(r.gpa, .next);
        }
        return r.make(.{ .act = .{ .id = @intCast(r.acts.items.len - 1), .exits = x.exits.items } });
    }

    pub fn enter(r: *Reader, label: ?Tok, dest: ?Local, is_loop: bool) !void {
        try r.loops.append(r.gpa, .{ .label = if (label) |t| r.tree.tokenSlice(t) else null, .dest = dest, .is_loop = is_loop });
    }
};
