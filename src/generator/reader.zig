//! What the generator knows while it reads one function: the acts, the waits and the locals so
//! far. The `reader_*.zig` files hold the calls that read text, statements, branches and loops.
const std = @import("std");
const core = @import("lower.zig");
const reader_text = @import("reader_text.zig");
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

pub const Error = std.mem.Allocator.Error || error{Refused};
pub const Act = struct { text: []const u8, ends: bool = false };
/// The comment that names the line of a wait.
pub const Wait = struct { mark: []const u8 };
pub const Local = struct { name: []const u8, field: []const u8, is_var: bool };
/// The local that a declaration makes.
pub const Dest = struct { name: []const u8, is_var: bool, ty: []const u8 };
/// How a branch takes its capture, and the text that keeps it.
pub const Store = struct { bar: []const u8 = "", text: []const u8 = "" };
const Loop = struct { label: ?[]const u8 };
/// A wait that a statement of its own took out, and where its result is.
const Hoist = struct { first: Tok, last: Tok, result: []const u8 };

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
    serial: u32 = 0,

    pub const copy = reader_text.copy;
    pub const copy_node = reader_text.copy_node;
    pub const typed = reader_text.typed;
    pub const type_text = reader_text.type_text;
    pub const mark = source_lines.mark;
    pub const new_text = reader_text.new_text;
    pub const hoist = reader_statement.hoist;
    pub const block = reader_statement.block;
    pub const list = reader_statement.list;
    pub const body_of = reader_statement.body_of;
    pub const statement = reader_statement.statement;
    pub const plain = reader_statement.plain;
    pub const local = reader_statement.local;
    pub const handled = reader_statement.handled;
    pub const choose = reader_branch.choose;
    pub const if_ = reader_branch.if_;
    pub const capture = reader_branch.capture;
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

    pub fn is_wait(r: *Reader, n: Node) bool {
        var buffer: [1]Node = undefined;
        const call = r.tree.fullCall(&buffer, n) orelse return false;
        return std.mem.eql(u8, r.tree.getNodeSource(call.ast.fn_expr), "await");
    }

    pub fn call_operand(r: *Reader, n: Node) Error!Node {
        var buffer: [1]Node = undefined;
        const call = r.tree.fullCall(&buffer, n).?;
        if (call.ast.params.len != 1) return r.refuse(r.tree.firstToken(n), "await takes one thing to wait for");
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

    pub fn has_wait(r: *Reader, n: Node) bool {
        return r.count_waits(r.tree.firstToken(n), r.tree.lastToken(n)) > 0;
    }

    /// Whether a statement is copied as written. One with an errdefer is not: a jump out of a
    /// Zig block runs its defers and not its errdefers.
    pub fn is_plain(r: *Reader, n: Node) bool {
        if (r.has_wait(n)) return false;
        for (r.tree.firstToken(n)..r.tree.lastToken(n) + 1) |t|
            if (r.tree.tokenTag(@intCast(t)) == .keyword_errdefer) return false;
        return true;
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

    pub fn enter(r: *Reader, label: ?Tok) !void {
        try r.loops.append(r.gpa, .{ .label = if (label) |t| r.tree.tokenSlice(t) else null });
    }
};
