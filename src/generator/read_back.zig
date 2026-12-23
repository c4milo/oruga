//! Reads a generated file back with Zig's parser, and compares each machine with the one that
//! `lower.zig` made. So a mistake in the text of a jump fails the build, and does not run.
//!
//! It checks where each arm goes, and in which arm a wait stays. It does not check what an act
//! does: the tests of `test/` do that.
const builtin = @import("builtin");
const std = @import("std");
const core = @import("lower.zig");
const Ast = std.zig.Ast;
const Node = Ast.Node.Index;
const Tok = Ast.TokenIndex;

pub const Machine = struct { name: []const u8, code: []const core.Instr };

pub const Error = std.mem.Allocator.Error || error{ReadBack};

/// The label of the switch of a machine.
const label = "_sw";

/// Fails when a machine of `text` is not the machine of `machines` with its name.
pub fn check(gpa: std.mem.Allocator, text: [:0]const u8, machines: []const Machine) Error!void {
    const tree = try Ast.parse(gpa, text, .zig);
    if (tree.errors.len != 0) return fail("the generated file", 0, "it does not parse");
    var found: usize = 0;
    for (tree.rootDecls()) |n| {
        const decl = tree.fullVarDecl(n) orelse continue;
        const name = tree.tokenSlice(decl.ast.mut_token + 1);
        for (machines) |m| {
            if (!std.mem.eql(u8, m.name, name)) continue;
            try check_machine(gpa, &tree, n, m);
            found += 1;
        }
    }
    if (found != machines.len) return fail("the generated file", 0, "a machine is missing");
}

fn fail(name: []const u8, arm: usize, why: []const u8) error{ReadBack} {
    // The test of this file makes each mistake on purpose.
    if (!builtin.is_test) std.debug.print("oruga: {s}, arm {d}: {s}. This is a mistake of oruga.\n", .{ name, arm, why });
    return error.ReadBack;
}

fn check_machine(gpa: std.mem.Allocator, tree: *const Ast, decl: Node, m: Machine) Error!void {
    const cases = find_switch(tree, decl) orelse return fail(m.name, 0, "it has no switch");
    // The last case is `else => unreachable`.
    if (cases.len != m.code.len + 1) return fail(m.name, cases.len, "the count of arms is wrong");
    for (cases[0..m.code.len], m.code, 0..) |node, instr, i| {
        const at: u32 = @intCast(i);
        const case = tree.fullSwitchCase(node).?;
        if (case.ast.values.len != 1 or number(tree, tree.firstToken(node)) != at)
            return fail(m.name, at, "it has another number");
        const read = try read_arm(gpa, tree, case.ast.target_expr);
        const want = try wanted(gpa, at, instr);
        if (!std.mem.eql(u32, read.jumps, want.jumps)) return fail(m.name, at, "it goes to another arm");
        if (read.stays != want.stays) return fail(m.name, at, "it stays in another arm");
        if (read.ends != want.ends) return fail(m.name, at, "it ends in another arm");
    }
}

/// The cases of the switch with the label of a machine. The nodes of a declaration follow it.
fn find_switch(tree: *const Ast, decl: Node) ?[]const Node {
    const last = tree.lastToken(decl);
    for (@intFromEnum(decl) + 1..tree.nodes.len) |i| {
        const n: Node = @enumFromInt(i);
        const t = tree.firstToken(n);
        if (t > last) return null;
        const full = tree.fullSwitch(n) orelse continue;
        if (std.mem.eql(u8, tree.tokenSlice(t), label)) return full.ast.cases;
    }
    return null;
}

/// Where an arm goes: each target once, from low to high.
const Arm = struct {
    jumps: []const u32,
    /// The state that it keeps when it returns with no result.
    stays: ?u32 = null,
    /// The state that it keeps when the machine ends.
    ends: ?u32 = null,
};

fn read_arm(gpa: std.mem.Allocator, tree: *const Ast, body: Node) Error!Arm {
    var jumps: std.ArrayList(u32) = .empty;
    var arm: Arm = .{ .jumps = &.{} };
    var t = tree.firstToken(body);
    while (t <= tree.lastToken(body)) : (t += 1) {
        const word = tree.tokenSlice(t);
        if (jumps_out(tree, t)) {
            // `continue :_sw 7`, or `continue :_sw _f.wait_finish(1, 2, value)`.
            if (number(tree, t + 3)) |to| try jumps.append(gpa, to);
        } else if (std.mem.eql(u8, word, "wait_finish")) {
            try jumps.append(gpa, number(tree, t + 2) orelse continue);
            try jumps.append(gpa, number(tree, t + 4) orelse continue);
        } else if (std.mem.eql(u8, word, "wait_end")) {
            arm.ends = number(tree, t + 2);
        } else if (std.mem.eql(u8, word, "state") and tree.tokenTag(t + 1) == .equal) {
            arm.stays = number(tree, t + 2);
        }
    }
    arm.jumps = distinct(jumps.items);
    return arm;
}

/// Whether `t` starts `continue :_sw`, or the `break :_b3 7` that ends `continue :_sw _b3: { ... }`.
fn jumps_out(tree: *const Ast, t: Tok) bool {
    return switch (tree.tokenTag(t)) {
        .keyword_continue => std.mem.eql(u8, tree.tokenSlice(t + 2), label),
        .keyword_break => std.mem.startsWith(u8, tree.tokenSlice(t + 2), "_b"),
        else => false,
    };
}

fn number(tree: *const Ast, t: Tok) ?u32 {
    if (tree.tokenTag(t) != .number_literal) return null;
    return std.fmt.parseInt(u32, tree.tokenSlice(t), 10) catch null;
}

fn wanted(gpa: std.mem.Allocator, at: u32, instr: core.Instr) Error!Arm {
    var jumps: std.ArrayList(u32) = .empty;
    var arm: Arm = .{ .jumps = &.{} };
    switch (instr) {
        .goto => |to| try jumps.append(gpa, to),
        .act => |a| for (a.exits) |x| try jumps.append(gpa, a.env.get(x)),
        .branch => |b| try jumps.appendSlice(gpa, &.{ b.yes, b.no }),
        .wait => |w| {
            try jumps.append(gpa, w.next);
            if (w.cut) |cut| try jumps.append(gpa, cut);
            arm.stays = at;
        },
        .done => arm.ends = at,
    }
    arm.jumps = distinct(jumps.items);
    return arm;
}

fn distinct(items: []u32) []const u32 {
    std.mem.sort(u32, items, {}, std.sort.asc(u32));
    var count: usize = 0;
    for (items) |item| {
        if (count > 0 and items[count - 1] == item) continue;
        items[count] = item;
        count += 1;
    }
    return items[0..count];
}

test "a wrong target, a wrong state and a missing arm are found" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    const code = [_]core.Instr{ .{ .done = .finished }, .{ .goto = 2 }, .{ .wait = .{ .id = 0, .next = 0, .cut = 1 } } };
    const machines = [_]Machine{.{ .name = "f_frame", .code = &code }};
    const head = "pub const f_frame = struct { fn wait_poll(_f: *_F) ?R { _sw: switch (_f.state) { 0 => return _f.wait_end(0), ";
    const wait_arm = "2 => { if (_f.halt) continue :_sw 1; _f.state = 2; return null; continue :_sw 0; }, ";
    const end = "else => unreachable, } } };";
    try check(gpa, head ++ "1 => continue :_sw 2, " ++ wait_arm ++ end, &machines);
    const wrong = [_][:0]const u8{
        head ++ "1 => continue :_sw 0, " ++ wait_arm ++ end,
        head ++ "1 => continue :_sw 2, 2 => { if (_f.halt) continue :_sw 1; _f.state = 1; continue :_sw 0; }, " ++ end,
        head ++ "1 => continue :_sw 2, 2 => { _f.state = 2; continue :_sw 0; }, " ++ end,
        head ++ "1 => continue :_sw 2, " ++ end,
        head ++ "3 => continue :_sw 2, " ++ wait_arm ++ end,
        "const other = 1;",
    };
    for (wrong) |text| try std.testing.expectError(error.ReadBack, check(gpa, text, &machines));
}
