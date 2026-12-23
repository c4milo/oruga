//! oruga <in.zig> <out.zig>: rewrites each function that waits into a state machine.
//! It reads its own output back before it writes the file (read_back.zig).
const std = @import("std");
const core = @import("lower.zig");
const read_back = @import("read_back.zig");
const reader = @import("reader.zig");
const reader_text = @import("reader_text.zig");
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
            const cut = if (w.cut) |c| try r.fmt("{{ _f.result = error.Stopped; continue :_sw {d}; }}\n", .{c}) else "";
            if (w.cut != null) try out.appendSlice(r.gpa, try r.fmt("                if (_f.halt and !_f.polled) {s}", .{cut}));
            try out.appendSlice(r.gpa, try r.fmt(
                \\                const _v = _f.w.w{d}.wait_poll() orelse {{
                \\                    _f.polled = true;
                \\                    _f.state = {d};
                \\                    return null;
                \\                }};
                \\                _f.polled = false;
                \\
            , .{ w.id, at }));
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
        const l = try r.declare(r.tree.tokenSlice(p.name_token.?), false, r.tree.getNodeSource(ty));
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
    if (stmts.len == 0 or r.tree.nodeTag(stmts[stmts.len - 1]) != .@"return") {
        var end = r.new_text();
        try end.write("_s.end_of_body(WaitResult, &_f.result);");
        stmt = try r.seq(stmt, try r.act(&end, false));
    }
    var lowering: core.Lowering = .{ .gpa = r.gpa };
    return lowering.compile(stmt);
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
    try out.appendSlice(r.gpa, try r.fmt("{s}_frame {{\n    return .{{{s} }};\n}}\n\n", .{ name, starts }));
    try out.appendSlice(r.gpa, try r.fmt(
        \\pub const {s}_frame = struct {{
        \\    const _F = @This();
        \\    pub const WaitResult = {s};
        \\{s}{s}    state: u16 = 3,
        \\    halt: bool = false,
        \\    polled: bool = false,
        \\    result: WaitResult = undefined,
        \\    w: union {{
    , .{ name, result, r.decls.items, r.fields.items }));
    for (r.waits.items, 0..) |w, i| try out.appendSlice(r.gpa, try r.fmt(" w{d}: {s},", .{ i, w.pending }));
    try out.appendSlice(r.gpa, " } = undefined,\n    r: union {");
    for (r.waits.items, 0..) |w, i| try out.appendSlice(r.gpa, try r.fmt(" r{d}: {s}.WaitResult,", .{ i, w.pending }));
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
        \\    pub fn wait_poll(_f: *_F) ?WaitResult {
        \\        _sw: switch (_f.state) {
        \\
    );
    for (code, 0..) |instr, at| try print_arm(r, out, at, instr);
    try out.appendSlice(r.gpa, "            else => unreachable,\n        }\n    }\n};\n");
    return .{ .name = try r.fmt("{s}_frame", .{name}), .code = code };
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(gpa);
    const source = try std.Io.Dir.cwd().readFileAllocOptions(io, args[1], gpa, .limited(1 << 20), .of(u8), 0);
    const tree = try Ast.parse(gpa, source, .zig);
    if (tree.errors.len != 0) return error.SourceDoesNotParse;
    var out: Out = .empty;
    try out.appendSlice(gpa, "// Generated. Do not edit.\n");
    var at: usize = 0;
    var failed = false;
    var machines: std.ArrayList(read_back.Machine) = .empty;
    for (0..tree.nodes.len) |i| {
        const n: Ast.Node.Index = @enumFromInt(i);
        if (i == 0 or tree.nodeTag(n) != .fn_decl) continue;
        const proto_node, const body = tree.nodeData(n).node_and_node;
        var r: reader.Reader = .{ .gpa = gpa, .tree = &tree, .path = args[1] };
        if (r.count_waits(tree.firstToken(body), tree.lastToken(body)) == 0) continue;
        var buffer: [1]Ast.Node.Index = undefined;
        const proto = tree.fullFnProto(&buffer, proto_node).?;
        const start = tree.tokenStart(proto.firstToken());
        try out.appendSlice(gpa, source[at..start]);
        if (function(&r, &out, proto, body)) |m| try machines.append(gpa, m) else |e| switch (e) {
            error.Refused => failed = true,
            else => return e,
        }
        at = tree.tokenStart(tree.lastToken(body)) + 1;
    }
    try out.appendSlice(gpa, source[at..]);
    try out.appendSlice(gpa, "\nconst _s = @import(\"oruga\");\n");
    if (failed) std.process.exit(1);
    try read_back.check(gpa, try gpa.dupeZ(u8, out.items), machines.items);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = args[2], .data = out.items });
}
