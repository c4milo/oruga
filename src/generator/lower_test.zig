//! Holds the Zig core to the Lean one: each handler of lower_vectors.txt gives the same machine.
const std = @import("std");
const core = @import("lower.zig");
const Stmt = core.Stmt;

const Reader = struct {
    s: []const u8,
    i: usize = 0,
    gpa: std.mem.Allocator,
    fn byte(r: *Reader) u8 {
        r.i += 1;
        return r.s[r.i - 1];
    }
    fn stmt(r: *Reader) !*const Stmt {
        const p = try r.gpa.create(Stmt);
        p.* = switch (r.byte()) {
            'k' => .skip,
            'w' => .{ .wait = 0 },
            'a' => blk: {
                var xs: std.ArrayList(core.Exit) = .empty;
                while (true) switch (r.byte()) {
                    'n' => try xs.append(r.gpa, .next),
                    'o' => try xs.append(r.gpa, .{ .ret = false }),
                    'e' => try xs.append(r.gpa, .{ .ret = true }),
                    'b' => try xs.append(r.gpa, .{ .brk = r.byte() - '0' }),
                    'c' => try xs.append(r.gpa, .{ .cont = r.byte() - '0' }),
                    '.' => {},
                    ',' => break,
                    else => unreachable,
                };
                break :blk .{ .act = .{ .id = 0, .exits = xs.items } };
            },
            's' => .{ .seq = .{ try r.stmt(), try r.stmt() } },
            'i' => .{ .ite = .{ .c = 0, .yes = try r.stmt(), .no = try r.stmt() } },
            'l' => .{ .loop = .{ .body = try r.stmt(), .post = try r.stmt() } },
            'd', 'x' => .{ .scope = .{ .err_only = r.s[r.i - 1] == 'x', .d = try r.stmt(), .rest = try r.stmt() } },
            else => unreachable,
        };
        return p;
    }
};

/// One arm, as proofs/Vectors.lean writes it.
fn write(out: *std.ArrayList(u8), gpa: std.mem.Allocator, instr: core.Instr) !void {
    switch (instr) {
        .goto => |t| try out.print(gpa, "g{d}", .{t}),
        .act => |a| for (a.exits, 0..) |x, i| {
            try out.append(gpa, if (i == 0) 'a' else '.');
            try out.print(gpa, "{d}", .{a.env.get(x)});
        },
        .branch => |b| try out.print(gpa, "b{d}.{d}", .{ b.yes, b.no }),
        .wait => |w| {
            try out.print(gpa, "w{d}", .{w.next});
            if (w.cut) |cut| try out.print(gpa, ".{d}", .{cut});
        },
        .done => try out.append(gpa, '.'),
    }
}

test "the Zig core gives the machine that the proved Lean one gives" {
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    var lines = std.mem.tokenizeScalar(u8, @embedFile("vectors"), '\n');
    var count: usize = 0;
    while (lines.next()) |line| : (count += 1) {
        _ = arena.reset(.retain_capacity);
        const gpa = arena.allocator();
        const space = std.mem.indexOfScalar(u8, line, ' ').?;
        var r: Reader = .{ .s = line[0..space], .gpa = gpa };
        var l: core.Lowering = .{ .gpa = gpa };
        var out: std.ArrayList(u8) = .empty;
        for (try l.compile(try r.stmt()), 0..) |instr, i| {
            if (i > 0) try out.append(gpa, ';');
            try write(&out, gpa, instr);
        }
        try std.testing.expectEqualStrings(line[space + 1 ..], out.items);
    }
    try std.testing.expect(count > 1_000);
}
