//! Writes a file of random handlers: random_source <seed> <out.zig>.
//! Each handler logs what it does, so a test sees each difference between it and its machine.
const std = @import("std");

const levels_count = 3;
/// A handler calls those of the level below its own alone, so a run stays short.
const level_size = 20;
const handlers_count = levels_count * level_size;
const depth_max = 3;
const statements_max = 3;

const Place = enum { body, cleanup };

const Loop = struct { id: u32, is_named: bool = false };

const Writer = struct {
    gpa: std.mem.Allocator,
    random: std.Random,
    out: std.ArrayList(u8) = .empty,
    serial: u32 = 0,
    /// The number of the handler.
    handler: u32 = 0,
    place: Place = .body,
    loops: std.ArrayList(Loop) = .empty,

    const Error = std.mem.Allocator.Error;

    fn put(w: *Writer, comptime format: []const u8, args: anytype) Error!void {
        try w.out.print(w.gpa, format, args);
    }

    fn id(w: *Writer) u32 {
        w.serial += 1;
        return w.serial;
    }

    fn chance(w: *Writer, one_in: u32) bool {
        return w.random.uintLessThan(u32, one_in) == 0;
    }

    /// Something to wait for that gives a number.
    fn number(w: *Writer) Error!void {
        const level = w.handler / level_size;
        if (level > 0 and w.chance(5)) {
            const callee = (level - 1) * level_size + w.random.uintLessThan(u32, level_size);
            return w.put("await(s.call(c, .{t}, h{d}))", .{ w.place, callee });
        }
        try w.put("await(s.number(c, .{t}, {d}))", .{ w.place, w.id() });
    }

    fn block(w: *Writer, depth: u32) Error!void {
        for (0..w.random.uintLessThan(u32, statements_max + 1)) |_| try w.statement(depth);
    }

    /// A stop does not run a `catch` or an `else` of the source, so the plain reading leaves here.
    fn caught(w: *Writer, depth: u32) Error!void {
        const e = w.id();
        try w.put("|e{d}| {{", .{e});
        if (w.place == .body) try w.put(" if (e{d} == error.Stopped) return e{d};", .{ e, e });
        try w.put(" c.log(e{d});\n", .{e});
        try w.block(depth + 1);
        try w.put("}}\n", .{});
    }

    fn statement(w: *Writer, depth: u32) Error!void {
        const simple = [_]*const fn (*Writer, u32) Error!void{ log, local, tried, jump };
        const nested = [_]*const fn (*Writer, u32) Error!void{
            handled, choice, waited_choice, unwrapped, while_loop, waited_loop, for_loop, switched, deferred, scope,
        };
        const deep = depth < depth_max and !w.chance(3);
        const choices: []const *const fn (*Writer, u32) Error!void = if (deep) &nested else &simple;
        try choices[w.random.uintLessThan(usize, choices.len)](w, depth);
    }

    fn log(w: *Writer, _: u32) Error!void {
        try w.put("c.log({d});\n", .{w.id()});
    }

    fn local(w: *Writer, _: u32) Error!void {
        if (w.place == .cleanup) return w.quiet();
        const v = w.id();
        try w.put("var v{d} = try ", .{v});
        try w.number();
        try w.put(";\nv{d} +%= sum;\nc.log(v{d});\n", .{ v, v });
    }

    /// A deferred statement cannot fail.
    fn quiet(w: *Writer) Error!void {
        const v = w.id();
        try w.put("const v{d} = ", .{v});
        try w.number();
        try w.put(" catch 7;\nc.log(v{d});\n", .{v});
    }

    fn tried(w: *Writer, _: u32) Error!void {
        if (w.place == .cleanup) return w.quiet();
        try w.put("sum +%= (try ", .{});
        try w.number();
        try w.put(") {s};\n", .{if (w.chance(2)) "*% c.pick(9)" else "+% sum"});
    }

    fn jump(w: *Writer, _: u32) Error!void {
        const loops = w.loops.items;
        if (loops.len > 0 and w.chance(2)) {
            const word = if (w.chance(2)) "break" else "continue";
            if (w.chance(2)) return w.put("if (c.flip()) {s};\n", .{word});
            const loop = &loops[w.random.uintLessThan(usize, loops.len)];
            loop.is_named = true;
            return w.put("if (c.flip()) {s} :l{d};\n", .{ word, loop.id });
        }
        if (w.place == .cleanup) return w.put("sum +%= 1;\n", .{});
        try w.put("if (c.pick(5) == 1) return {s};\n", .{if (w.chance(2)) "sum" else "error.Bad"});
    }

    fn handled(w: *Writer, depth: u32) Error!void {
        try w.put("await(s.mark(c, .{t}, {d})) catch ", .{ w.place, w.id() });
        try w.caught(depth);
        w.out.items.len -= 1;
        try w.put(";\n", .{});
    }

    fn branches(w: *Writer, depth: u32) Error!void {
        try w.put("{{\n", .{});
        try w.block(depth + 1);
        if (w.chance(2)) {
            try w.put("}} else {{\n", .{});
            try w.block(depth + 1);
        }
        try w.put("}}\n", .{});
    }

    fn choice(w: *Writer, depth: u32) Error!void {
        try w.put("if (c.flip()) ", .{});
        try w.branches(depth);
    }

    fn waited_choice(w: *Writer, depth: u32) Error!void {
        if (w.place == .cleanup) return w.choice(depth);
        try w.put("if ((try ", .{});
        try w.number();
        try w.put(") % 2 == 0) ", .{});
        try w.branches(depth);
    }

    fn unwrapped(w: *Writer, depth: u32) Error!void {
        const v = w.id();
        try w.put("if (", .{});
        try w.number();
        try w.put(") |v{d}| {{ c.log(v{d});\n", .{ v, v });
        try w.block(depth + 1);
        try w.put("}} else ", .{});
        try w.caught(depth);
    }

    /// Writes a loop's head after its body, because an unused label is an error in Zig.
    fn loop_of(w: *Writer, head: []const u8, first: []const u8, depth: u32) Error!void {
        const before = w.out;
        w.out = .empty;
        const n = w.id();
        try w.loops.append(w.gpa, .{ .id = n });
        try w.block(depth + 1);
        const is_named = w.loops.pop().?.is_named;
        const body = w.out.items;
        w.out = before;
        if (is_named) try w.put("l{d}: ", .{n});
        try w.put("{s} {{\n{s}{s}}}\n", .{ head, first, body });
    }

    fn while_loop(w: *Writer, depth: u32) Error!void {
        const head = if (w.chance(2)) "while (c.flip())" else "while (c.flip()) : (sum +%= 3)";
        try w.loop_of(head, "", depth);
    }

    fn waited_loop(w: *Writer, depth: u32) Error!void {
        if (w.place == .cleanup) return w.while_loop(depth);
        const before = w.out;
        w.out = .empty;
        try w.put("while ((try ", .{});
        try w.number();
        try w.put(") % 3 == 1 and c.flip())", .{});
        const head = w.out.items;
        w.out = before;
        try w.loop_of(head, "", depth);
    }

    fn for_loop(w: *Writer, depth: u32) Error!void {
        const v = w.id();
        const head = try std.fmt.allocPrint(w.gpa, "for (\"xyz\", {d}..) |a{d}, b{d}|", .{ w.random.uintLessThan(u32, 9), v, v });
        const first = try std.fmt.allocPrint(w.gpa, "c.log(a{d} + b{d});\n", .{ v, v });
        try w.loop_of(head, first, depth);
    }

    fn switched(w: *Writer, depth: u32) Error!void {
        try w.put("switch (c.pick(4)) {{\n", .{});
        for ([_][]const u8{ "0", "1, 2", "else" }) |case| {
            try w.put("{s} => {{\n", .{case});
            try w.block(depth + 1);
            try w.put("}},\n", .{});
        }
        try w.put("}}\n", .{});
    }

    fn deferred(w: *Writer, depth: u32) Error!void {
        if (w.place == .cleanup) return w.scope(depth);
        const loops = w.loops;
        w.loops = .empty;
        w.place = .cleanup;
        try w.put("{s} {{\n", .{if (w.chance(2)) "defer" else "errdefer"});
        try w.block(depth + 1);
        try w.put("}}\n", .{});
        w.place = .body;
        w.loops = loops;
    }

    fn scope(w: *Writer, depth: u32) Error!void {
        try w.put("{{\n", .{});
        try w.block(depth + 1);
        try w.put("}}\n", .{});
    }
};

pub fn main(init: std.process.Init) !void {
    const gpa = init.arena.allocator();
    const args = try init.minimal.args.toSlice(gpa);
    var prng: std.Random.DefaultPrng = .init(try std.fmt.parseInt(u64, args[1], 10));
    var w: Writer = .{ .gpa = gpa, .random = prng.random() };
    try w.put("const s = @import(\"steps\");\nconst await = s.await;\n", .{});
    for (0..handlers_count) |n| {
        w.handler = @intCast(n);
        try w.put("pub fn h{d}(c: *s.Ctx) s.Failure!u64 {{\nvar sum: u64 = 1;\nsum +%= try await(s.number(c, .body, 0));\n", .{n});
        for (0..statements_max) |_| try w.statement(0);
        try w.put("return sum;\n}}\n", .{});
    }
    try w.put("pub const all = .{{", .{});
    for (0..handlers_count) |n| try w.put(" h{d},", .{n});
    try w.put(" }};\n", .{});
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = args[2], .data = w.out.items });
}
