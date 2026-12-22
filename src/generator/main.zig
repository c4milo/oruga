//! generate <in.zig> <out.zig>: rewrites each function that waits into a state machine.
const std = @import("std");
const core = @import("lower.zig");
const read = @import("read.zig");
const Ast = std.zig.Ast;

const Out = std.ArrayList(u8);

/// An act's text with its marks replaced by arm numbers.
fn print_act(r: *read.Reader, out: *Out, text: []const u8, exits: []const core.Exit, env: *const core.Env) !void {
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        if (text[i] != 1) {
            try out.append(r.gpa, text[i]);
            continue;
        }
        try out.appendSlice(r.gpa, try r.fmt("{d}", .{env.get(exits[text[i + 1] - 32])}));
        i += 2;
    }
}

fn print_arm(r: *read.Reader, out: *Out, at: usize, instr: core.Instr, code: []const core.Instr) !void {
    _ = code;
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

fn function(r: *read.Reader, out: *Out, proto: Ast.full.FnProto, body: Ast.Node.Index) !void {
    const tree = r.tree;
    const name = tree.tokenSlice(proto.name_token.?);
    const result_node = proto.ast.return_type.unwrap().?;
    var result = tree.getNodeSource(result_node);
    const inferred = tree.tokenTag(tree.firstToken(result_node) - 1) == .bang;
    if (inferred) result = try r.fmt("anyerror!{s}", .{result}) else if (tree.nodeTag(result_node) == .error_union) {
        const sets, const payload = tree.nodeData(result_node).node_and_node;
        result = try r.fmt("({s} || error{{Stopped}})!{s}", .{ tree.getNodeSource(sets), tree.getNodeSource(payload) });
    } else return r.refuse(tree.firstToken(result_node), "a handler that waits returns an error union: a stop ends it with an error");
    var starts: Out = .empty;
    var it = proto.iterate(tree);
    while (it.next()) |p| {
        const ty = p.type_expr orelse return r.refuse(proto.lparen, "anytype cannot be a parameter of a handler that waits");
        if (p.comptime_noalias != null) return r.refuse(p.comptime_noalias.?, "a comptime parameter is not supported here");
        const l = try r.declare(tree.tokenSlice(p.name_token.?), false, tree.getNodeSource(ty));
        if (std.mem.eql(u8, l.name, "_")) continue;
        try r.locals.append(r.gpa, l);
        try starts.appendSlice(r.gpa, try r.fmt(" .{s} = {s},", .{ l.field, l.name }));
    }
    var buffer: [2]Ast.Node.Index = undefined;
    const stmts = try r.gpa.dupe(Ast.Node.Index, tree.blockStatements(&buffer, body).?);
    var end = r.new_text();
    try end.write("_s.end_of_body(@TypeOf(_f.result), &_f.result);");
    const falls = stmts.len == 0 or switch (tree.nodeTag(stmts[stmts.len - 1])) {
        .@"return", .unreachable_literal => false,
        else => true,
    };
    var stmt = try r.block(stmts);
    if (falls) stmt = try r.seq(stmt, try r.act(&end, false));
    var lowering: core.Lowering = .{ .gpa = r.gpa };
    const code = try lowering.compile(stmt);

    // The function: it makes the frame and starts nothing.
    try out.appendSlice(r.gpa, tree.source[tree.tokenStart(proto.firstToken())..tree.tokenStart(tree.firstToken(result_node) - @intFromBool(inferred))]);
    try out.appendSlice(r.gpa, try r.fmt("{s}_frame {{\n    return .{{{s} }};\n}}\n\n", .{ name, starts.items }));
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
    for (code, 0..) |instr, at| try print_arm(r, out, at, instr, code);
    try out.appendSlice(r.gpa, "            else => unreachable,\n        }\n    }\n};\n");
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
    for (0..tree.nodes.len) |i| {
        const n: Ast.Node.Index = @enumFromInt(i);
        if (i == 0 or tree.nodeTag(n) != .fn_decl) continue;
        const proto_node, const body = tree.nodeData(n).node_and_node;
        var r: read.Reader = .{ .gpa = gpa, .tree = &tree, .path = args[1] };
        if (r.count_waits(tree.firstToken(body), tree.lastToken(body)) == 0) continue;
        var buffer: [1]Ast.Node.Index = undefined;
        const proto = tree.fullFnProto(&buffer, proto_node).?;
        const start = tree.tokenStart(proto.firstToken());
        try out.appendSlice(gpa, source[at..start]);
        function(&r, &out, proto, body) catch |e| switch (e) {
            error.Refused => failed = true,
            else => return e,
        };
        at = tree.tokenStart(tree.lastToken(body)) + 1;
    }
    try out.appendSlice(gpa, source[at..]);
    try out.appendSlice(gpa, "\nconst _s = @import(\"oruga\");\n");
    if (failed) std.process.exit(1);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = args[2], .data = out.items });
}
