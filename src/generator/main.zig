//! oruga <in.zig> <out.zig> [name]: rewrites each function that waits into a state machine.
//! Errors and comments call the source `name`, or <in.zig> without it.
//! It reads its own output back before it writes the file (read_back.zig).
const std = @import("std");
const core = @import("lower.zig");
const read_back = @import("read_back.zig");
const reader = @import("reader.zig");
const reader_text = @import("reader_text.zig");
const source_errors = @import("source_errors.zig");
const source_lines = @import("source_lines.zig");
const Ast = std.zig.Ast;

const Out = std.ArrayList(u8);

/// An act's text with its marks replaced by arm numbers.
fn print_act(r: *reader.Reader, out: *Out, text: []const u8, exits: []const core.Exit, env: *const core.Env) !void {
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        if (text[i] != reader_text.mark_open) {
            try out.append(r.gpa, text[i]);
            continue;
        }
        try out.appendSlice(r.gpa, try r.fmt("{d}", .{env.get(exits[text[i + 1] - reader_text.mark_base])}));
        // The index and the closing mark.
        i += 2;
    }
}

/// The error of a wait for a promise in a `defer`. A stop does not end it, so a cycle would never end.
const promise_in_cleanup = "a defer or an errdefer cannot wait for a promise, and neither can a function that it waits for: wait before it, and keep the result";

fn print_arm(r: *reader.Reader, out: *Out, at: usize, instr: core.Instr) !void {
    switch (instr) {
        .goto => |l| try out.appendSlice(r.gpa, try r.fmt("            {d} => continue :_sw {d},\n", .{ at, l })),
        .act => |a| {
            try out.appendSlice(r.gpa, try r.fmt("            {d} => {{\n                ", .{at}));
            const act = r.acts.items[a.id];
            try print_act(r, out, act.text, a.exits, a.env);
            if (!act.ends) try out.appendSlice(r.gpa, try r.fmt("\n                continue :_sw {d};", .{a.env.get(.next)}));
            try out.appendSlice(r.gpa, "\n            },\n");
        },
        .branch => |b| try out.appendSlice(r.gpa, try r.fmt(
            "            {d} => if ({s}) continue :_sw {d} else continue :_sw {d},\n",
            .{ at, r.acts.items[b.c].text, b.yes, b.no },
        )),
        .wait => |w| {
            try out.appendSlice(r.gpa, try r.fmt("            {d} => {{\n", .{at}));
            const mark = r.waits.items[w.id].mark;
            const cut = if (w.cut) |c| try r.fmt("{{ _f.result = error.Stopped; continue :_sw {d}; }}\n", .{c}) else "";
            if (w.cut != null) {
                // After a stop, a wait for a promise ends at the next poll. This does not stop the call.
                try out.appendSlice(r.gpa, try r.fmt("                if (_f.halt and (!_f.polled or _A{d})) {s}", .{ w.id, cut }));
            } else {
                // Only a wait in a cleanup has no cut.
                try out.appendSlice(r.gpa, try r.fmt("                if (_W{d}) @compileError(\"{s}\");{s}\n", .{ w.id, promise_in_cleanup, mark }));
            }
            try out.appendSlice(r.gpa, try r.fmt(
                \\                const _v = _f.w.w{d}.wait_poll() orelse {{{s}
                \\                    _f.polled = true;
                \\                    _f.state = {d};
                \\                    return null;
                \\                }};
                \\                _f.polled = false;
                \\
            , .{ w.id, mark, at }));
            if (w.cut != null) try out.appendSlice(r.gpa, try r.fmt("                if (_f.halt) {s}", .{cut}));
            try out.appendSlice(r.gpa, try r.fmt("                _f.r = .{{ .r{d} = _v }};\n                continue :_sw {d};\n            }},\n", .{ w.id, w.next }));
        },
        .done => try out.appendSlice(r.gpa, try r.fmt("            {d} => return _f.wait_end({d}),\n", .{ at, at })),
    }
}

/// The type that the machine's wait gives: the function's error union, with a stop's error.
fn result_type(r: *reader.Reader, proto: Ast.full.FnProto) ![]const u8 {
    const tree = r.tree;
    const node = proto.ast.return_type.unwrap().?;
    const source = tree.getNodeSource(node);
    if (is_inferred(tree, node)) return r.fmt("anyerror!{s}", .{source});
    if (tree.nodeTag(node) != .error_union)
        return r.refuse(tree.firstToken(node), "a function that waits returns an error union: a stop ends it with an error");
    const set, const payload = tree.nodeData(node).node_and_node;
    return r.fmt("({s} || error{{Stopped}})!{s}", .{ tree.getNodeSource(set), tree.getNodeSource(payload) });
}

/// Whether a return type is `!T`.
fn is_inferred(tree: *const Ast, node: Ast.Node.Index) bool {
    return tree.tokenTag(tree.firstToken(node) - 1) == .bang;
}

/// Keeps each parameter in the frame, and returns the fields that the function sets.
fn parameters(r: *reader.Reader, proto: Ast.full.FnProto) ![]const u8 {
    var starts: Out = .empty;
    var it = proto.iterate(r.tree);
    while (it.next()) |p| {
        const ty = p.type_expr orelse return r.refuse(proto.lparen, "anytype cannot be a parameter of a function that waits");
        if (p.comptime_noalias) |t| return r.refuse(t, "a comptime parameter is not supported here");
        const l = try r.declare(r.tree.tokenSlice(p.name_token.?), false, try r.type_text(ty));
        if (std.mem.eql(u8, l.name, "_")) continue;
        try r.locals.append(r.gpa, l);
        try starts.appendSlice(r.gpa, try r.fmt(" .{s} = {s},", .{ l.field, l.name }));
    }
    return starts.items;
}

/// The machine of a function's body.
fn machine(r: *reader.Reader, body: Ast.Node.Index) ![]const core.Instr {
    var buffer: [2]Ast.Node.Index = undefined;
    const stmts = try r.gpa.dupe(Ast.Node.Index, r.tree.blockStatements(&buffer, body).?);
    var stmt = try r.block(stmts);
    var lowering: core.Lowering = .{ .gpa = r.gpa };
    if (goes_on(try lowering.exits(true, stmt))) {
        var end = r.new_text();
        try end.write("_s.end_of_body(WaitResult, &_f.result);");
        end.last = r.tree.lastToken(body);
        stmt = try r.seq(stmt, try r.act(&end, false));
    }
    return lowering.compile(stmt);
}

/// Whether a body with these exits can end without a return.
fn goes_on(exits: []const core.Exit) bool {
    for (exits) |exit| if (exit == .next) return true;
    return false;
}

fn function(r: *reader.Reader, out: *Out, proto: Ast.full.FnProto, body: Ast.Node.Index) !read_back.Machine {
    const tree = r.tree;
    const name = tree.tokenSlice(proto.name_token.?);
    const result = try result_type(r, proto);
    const starts = try parameters(r, proto);
    const code = try machine(r, body);

    // The function: it makes the frame and starts nothing.
    const result_node = proto.ast.return_type.unwrap().?;
    const head_end = tree.firstToken(result_node) - @intFromBool(is_inferred(tree, result_node));
    try out.appendSlice(r.gpa, tree.source[tree.tokenStart(proto.firstToken())..tree.tokenStart(head_end)]);
    try out.appendSlice(r.gpa, try r.fmt("{s}_frame {{{s}\n    return .{{{s} }};\n}}\n\n", .{ name, try r.mark(head_end), starts }));
    try r.decls.appendSlice(r.gpa, "    pub const waits_for_promise = false");
    for (0..r.waits.items.len) |i| try r.decls.appendSlice(r.gpa, try r.fmt(" or _W{d}", .{i}));
    try r.decls.appendSlice(r.gpa, ";\n");
    try out.appendSlice(r.gpa, try r.fmt(
        \\pub const {s}_frame = struct {{
        \\    const _F = @This();
        \\    pub const WaitResult = {s};{s}
        \\{s}{s}    state: u16 = 3,
        \\    halt: bool = false,
        \\    polled: bool = false,
        \\    result: WaitResult = undefined,
        \\    w: union {{
    , .{ name, result, try r.mark(head_end), r.decls.items, r.fields.items }));
    for (0..r.waits.items.len) |i| try out.appendSlice(r.gpa, try r.fmt(" w{d}: _P{d},", .{ i, i }));
    try out.appendSlice(r.gpa, " } = undefined,\n    r: union {");
    for (0..r.waits.items.len) |i| try out.appendSlice(r.gpa, try r.fmt(" r{d}: _R{d},", .{ i, i }));
    try out.appendSlice(r.gpa,
        \\ } = undefined,
        \\
        \\    inline fn wait_finish(_f: *_F, ok: u16, err: u16, value: WaitResult) u16 {
        \\        _f.result = value;
        \\        return if (value) |_| ok else |_| err;
        \\    }
        \\
        \\    fn wait_end(_f: *_F, state: u16) WaitResult {
        \\        _f.state = state;
        \\        return _f.result;
        \\    }
        \\
        \\    pub fn wait_stop(_f: *_F) void {
        \\        if (_f.halt) return;
        \\        _f.halt = true;
        \\        if (_f.polled) switch (_f.state) {
        \\
    );
    for (code, 0..) |instr, at| if (instr == .wait and instr.wait.cut != null)
        try out.appendSlice(r.gpa, try r.fmt("            {d} => _f.w.w{d}.wait_stop(),\n", .{ at, instr.wait.id }));
    try out.appendSlice(r.gpa,
        \\            else => {},
        \\        };
        \\    }
        \\
        \\
    );
    try print_wait_blocked(r, out, code);
    try out.appendSlice(r.gpa,
        \\    pub fn wait_poll(_f: *_F) ?WaitResult {
        \\        _sw: switch (_f.state) {
        \\
    );
    for (code, 0..) |instr, at| try print_arm(r, out, at, instr);
    try out.appendSlice(r.gpa, "            else => unreachable,\n        }\n    }\n};\n");
    return .{ .name = try r.fmt("{s}_frame", .{name}), .code = code };
}

/// The frame's `wait_blocked`. A wait in a cleanup has no cut, and waits for no promise. After a stop, the
/// frame leaves any other wait for a promise at its next poll.
fn print_wait_blocked(r: *reader.Reader, out: *Out, code: []const core.Instr) !void {
    var arms: Out = .empty;
    for (code, 0..) |instr, at| if (instr == .wait and instr.wait.cut != null)
        try arms.appendSlice(r.gpa, try r.fmt("            {d} => _s.is_blocked(&_f.w.w{d}, _g),\n", .{ at, instr.wait.id }));
    try out.appendSlice(r.gpa, try r.fmt(
        \\    pub fn wait_blocked(_f: *const _F, {s}: *const _s.Group) bool {{
        \\        return _f.polled and !_f.halt and switch (_f.state) {{
        \\{s}            else => false,
        \\        }};
        \\    }}
        \\
        \\
    , .{ if (arms.items.len == 0) "_" else "_g", arms.items }));
}

/// What a run wrote so far.
const Output = struct {
    text: Out = .empty,
    machines: std.ArrayList(read_back.Machine) = .empty,
    /// Whether oruga refused a function.
    refused: bool = false,
};

/// The first token of each wait of a file, in order.
fn find_waits(gpa: std.mem.Allocator, tree: *const Ast) ![]const Ast.TokenIndex {
    var tokens: std.ArrayList(Ast.TokenIndex) = .empty;
    for (1..tree.nodes.len) |i| {
        const n: Ast.Node.Index = @enumFromInt(i);
        if (reader.is_wait_of(tree, n)) try tokens.append(gpa, tree.firstToken(n));
    }
    std.mem.sort(Ast.TokenIndex, tokens.items, {}, std.sort.asc(Ast.TokenIndex));
    return tokens.items;
}

/// The node after the last one of the function `n`.
fn end_of(tree: *const Ast, n: Ast.Node.Index) u32 {
    const first = tree.firstToken(n);
    const last = tree.lastToken(n);
    var end: u32 = @intFromEnum(n) + 1;
    while (end < tree.nodes.len) : (end += 1) {
        const t = tree.firstToken(@enumFromInt(end));
        if (t < first or t > last) break;
    }
    return end;
}

/// Rewrites each function that waits, and copies the rest.
fn rewrite(gpa: std.mem.Allocator, tree: *const Ast, path: []const u8) !Output {
    var o: Output = .{};
    const waits = try find_waits(gpa, tree);
    var rest: reader.Reader = .{
        .gpa = gpa,
        .tree = tree,
        .path = path,
        .wait_tokens = waits,
        .line_ends = try source_lines.find_ends(gpa, tree.source),
        .nodes = .{ .first = 0, .end = 0 },
    };
    try o.text.appendSlice(gpa, "// Generated. Do not edit. A comment at the end of a line names its line in the source.\n");
    try o.text.appendSlice(gpa, tree.source[0..tree.tokenStart(0)]);
    var at: Ast.TokenIndex = 0;
    for (1..tree.nodes.len) |i| {
        const n: Ast.Node.Index = @enumFromInt(i);
        if (tree.nodeTag(n) != .fn_decl) continue;
        const proto_node, const body = tree.nodeData(n).node_and_node;
        if (!rest.has_wait(body)) continue;
        var r = rest;
        r.nodes = .{ .first = @intCast(i), .end = end_of(tree, n) };
        var buffer: [1]Ast.Node.Index = undefined;
        const proto = tree.fullFnProto(&buffer, proto_node).?;
        try source_lines.put_tokens(&rest, &o.text, at, proto.firstToken());
        if (function(&r, &o.text, proto, body)) |m| try o.machines.append(gpa, m) else |e| switch (e) {
            error.Refused => o.refused = true,
            else => return e,
        }
        at = tree.lastToken(body) + 1;
        try source_lines.put_gap(&rest, &o.text, at - 1);
    }
    // The last token is the end of the file.
    try source_lines.put_tokens(&rest, &o.text, at, @intCast(tree.tokens.len - 1));
    try o.text.appendSlice(gpa, "\nconst _s = @import(\"oruga\");\n");
    return o;
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(gpa);
    const path = if (args.len > 3) args[3] else args[1];
    const source = try std.Io.Dir.cwd().readFileAllocOptions(io, args[1], gpa, .limited(1 << 20), .of(u8), 0);
    const tree = try Ast.parse(gpa, source, .zig);
    if (tree.errors.len != 0) {
        _ = try source_errors.report(gpa, io, tree, path);
        std.process.exit(1);
    }
    // What oruga refuses comes first: it says what to write in place of a wait.
    const o = try rewrite(gpa, &tree, path);
    if (o.refused or try source_errors.report(gpa, io, tree, path)) std.process.exit(1);
    try read_back.check(gpa, try gpa.dupeZ(u8, o.text.items), o.machines.items);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = args[2], .data = o.text.items });
}
