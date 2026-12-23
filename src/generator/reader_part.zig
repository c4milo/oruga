//! The parts of an expression, in the order in which Zig evaluates them.
const std = @import("std");
const reader = @import("reader.zig");
const reader_pointer = @import("reader_pointer.zig");
const Ast = std.zig.Ast;
const Node = Ast.Node.Index;
const Reader = reader.Reader;
const Error = reader.Error;
const Want = reader.Want;

/// What the whole expression does with a part.
pub const Role = enum {
    /// Reads its value.
    value,
    /// Reads or writes where it is.
    place,
    /// Calls a method of it, or takes the address of a field of it.
    object,
    /// Takes a slice or an item of it.
    sliced,
};

/// Where the type of a part comes from. Its text is long, so it is written only when needed.
pub const Expected = union(enum) {
    argument: struct { callee: Node, index: usize, ty: ?[]const u8 },
    field: struct { of: []const u8, name: []const u8 },
    item: []const u8,
    known: []const u8,
};

pub const Part = struct { node: Node, role: Role = .value, ty: ?Expected = null };

/// The parts of `n`, or null when a wait inside it does not always run once and in order.
pub fn parts(r: *Reader, n: Node, want: Want) Error!?[]const Part {
    var list: std.ArrayList(Part) = .empty;
    const tree = r.tree;
    const data = tree.nodeData(n);
    switch (tree.nodeTag(n)) {
        .@"try", .bool_not, .negation, .negation_wrap, .bit_not, .deref => try add(r, &list, data.node, .value, null),
        .@"return" => try add(r, &list, data.opt_node.unwrap() orelse return list.items, .value, .{ .known = "WaitResult" }),
        .@"break" => try add(r, &list, data.opt_token_and_opt_node[1].unwrap() orelse return list.items, .value, null),
        .grouped_expression => try add(r, &list, data.node_and_token[0], .value, if (want.ty) |ty| .{ .known = ty } else null),
        .field_access, .unwrap_optional => try add(r, &list, data.node_and_token[0], .value, null),
        // The right side runs only at times, and `flow` reads it when it needs steps.
        .@"catch", .@"orelse", .bool_and, .bool_or => try add(r, &list, data.node_and_node[0], .value, null),
        .address_of => {
            const inner = reader_pointer.ungrouped(r, data.node);
            const root = reader_pointer.root_of(r, inner);
            const role: Role = if (reader_pointer.is_place(r, inner)) .place else .value;
            try add(r, &list, root, if (root == inner) role else .object, null);
        },
        .array_access => {
            try add(r, &list, data.node_and_node[0], .sliced, null);
            try add(r, &list, data.node_and_node[1], .value, null);
        },
        else => |tag| {
            if (is_operator(tag)) {
                try add(r, &list, data.node_and_node[0], .value, null);
                try add(r, &list, data.node_and_node[1], .value, null);
            } else if (!try add_many(r, &list, n, want)) return null;
        },
    }
    return list.items;
}

fn add(r: *Reader, list: *std.ArrayList(Part), n: Node, role: Role, ty: ?Expected) Error!void {
    try list.append(r.gpa, .{ .node = n, .role = role, .ty = ty });
}

/// The parts of a call, a builtin, a slice or a value written in braces.
fn add_many(r: *Reader, list: *std.ArrayList(Part), n: Node, want: Want) Error!bool {
    var one: [1]Node = undefined;
    var two: [2]Node = undefined;
    if (r.tree.fullCall(&one, n)) |call| {
        try add_callee(r, list, call.ast.fn_expr);
        for (call.ast.params, 0..) |p, i|
            try add(r, list, p, .value, .{ .argument = .{ .callee = call.ast.fn_expr, .index = i, .ty = want.ty } });
        return true;
    }
    if (r.tree.builtinCallParams(&two, n)) |params| {
        for (params) |p| try add(r, list, p, .value, null);
        return true;
    }
    if (r.tree.fullSlice(n)) |s| {
        try add(r, list, s.ast.sliced, .sliced, null);
        try add(r, list, s.ast.start, .value, null);
        for ([_]Ast.Node.OptionalIndex{ s.ast.end, s.ast.sentinel }) |end|
            if (end.unwrap()) |e| try add(r, list, e, .value, null);
        return true;
    }
    return add_braces(r, list, n, want);
}

/// The fields of `.{ .a = 1 }`, or the items of `.{ 1, 2 }`.
fn add_braces(r: *Reader, list: *std.ArrayList(Part), n: Node, want: Want) Error!bool {
    var two: [2]Node = undefined;
    if (r.tree.fullStructInit(&two, n)) |init| {
        const of = try braces_type(r, n, init.ast.type_expr, want);
        for (init.ast.fields) |f| {
            // The tokens before a field's value: its name and `=`.
            const name = r.tree.tokenSlice(r.tree.firstToken(f) - 2);
            try add(r, list, f, .value, if (of) |ty| .{ .field = .{ .of = ty, .name = name } } else null);
        }
        return true;
    }
    const init = r.tree.fullArrayInit(&two, n) orelse return false;
    const of = try braces_type(r, n, init.ast.type_expr, want);
    for (init.ast.elements) |e| try add(r, list, e, .value, if (of) |ty| .{ .item = ty } else null);
    return true;
}

fn braces_type(r: *Reader, n: Node, written: Ast.Node.OptionalIndex, want: Want) Error!?[]const u8 {
    return if (written == .none) want.ty else try r.typed("{s}", n);
}

/// Zig evaluates the object of a method before the arguments.
fn add_callee(r: *Reader, list: *std.ArrayList(Part), callee: Node) Error!void {
    switch (r.tree.nodeTag(callee)) {
        .identifier, .enum_literal => {},
        .field_access => {
            const root = reader_pointer.root_of(r, r.tree.nodeData(callee).node_and_token[0]);
            if (r.tree.nodeTag(root) != .identifier) try add(r, list, root, .object, null);
        },
        else => try add(r, list, callee, .value, null),
    }
}

/// The text of the type that `e` names.
pub fn type_of(r: *Reader, e: Expected) Error!?[]const u8 {
    switch (e) {
        .known => |ty| return ty,
        .field => |f| return try r.fmt("_s.Field({s}, \"{s}\")", .{ f.of, f.name }),
        .item => |ty| return try r.fmt("_s.Item({s})", .{ty}),
        .argument => |a| {
            if (r.tree.nodeTag(a.callee) == .enum_literal) {
                const name = r.tree.tokenSlice(r.tree.nodeMainToken(a.callee));
                return try r.fmt("_s.Param(@TypeOf(@field({s}, \"{s}\")), {d})", .{ a.ty orelse return null, name, a.index });
            }
            if (r.tree.nodeTag(a.callee) != .field_access)
                return try r.fmt("_s.Param({s}, {d})", .{ try r.typed("{s}", a.callee), a.index });
            const object, const name = r.tree.nodeData(a.callee).node_and_token;
            const of = try r.typed("{s}", object);
            return try r.fmt("if ({s} == type) _s.Param({s}, {d}) else _s.MethodParam({s}, \"{s}\", {d})", .{
                of, try r.typed("{s}", a.callee), a.index, of, r.tree.tokenSlice(name), a.index,
            });
        },
    }
}

/// An operator that evaluates both sides, the left one first.
fn is_operator(tag: Ast.Node.Tag) bool {
    return switch (tag) {
        .equal_equal, .bang_equal, .less_than, .greater_than, .less_or_equal, .greater_or_equal => true,
        .mul, .div, .mod, .array_mult, .mul_wrap, .mul_sat => true,
        .add, .sub, .array_cat, .add_wrap, .sub_wrap, .add_sat, .sub_sat => true,
        .shl, .shl_sat, .shr, .bit_and, .bit_xor, .bit_or => true,
        else => false,
    };
}

/// Whether to keep the parts of `n` and evaluate `n` itself late. This is right for what only
/// computes, and needed for what takes its type from its place, as `.{ .id = 1 }` does.
pub fn is_composite(r: *Reader, n: Node) bool {
    const tag = r.tree.nodeTag(n);
    if (is_operator(tag)) return true;
    switch (tag) {
        .bool_not, .negation, .negation_wrap, .bit_not, .grouped_expression => return true,
        .address_of => return true,
        else => {},
    }
    var two: [2]Node = undefined;
    if (r.tree.fullStructInit(&two, n) != null or r.tree.fullArrayInit(&two, n) != null) return true;
    if (r.tree.builtinCallParams(&two, n) == null) return false;
    const name = r.tree.tokenSlice(r.tree.nodeMainToken(n));
    for (pure_builtins) |pure| if (std.mem.eql(u8, name, pure)) return true;
    return false;
}

/// Builtins that only compute. The ones that convert take their type from their place.
const pure_builtins = [_][]const u8{
    "@as",       "@intCast",     "@floatCast",   "@ptrCast",      "@alignCast",    "@constCast",    "@bitCast",
    "@truncate", "@enumFromInt", "@intFromEnum", "@floatFromInt", "@intFromFloat", "@intFromBool",  "@intFromError",
    "@min",      "@max",         "@sizeOf",      "@TypeOf",       "@tagName",      "@errorName",    "@splat",
    "@divFloor", "@divTrunc",    "@divExact",    "@mod",          "@rem",          "@errorFromInt", "@errorCast",
};

/// Whether an expression gives the same value before and after a wait.
pub fn is_stable(r: *Reader, n: Node) bool {
    return switch (r.tree.nodeTag(n)) {
        .number_literal, .char_literal, .string_literal, .multiline_string_literal, .enum_literal => true,
        .error_value, .unreachable_literal, .@"comptime", .anyframe_literal => true,
        .optional_type, .array_type, .array_type_sentinel, .error_union, .merge_error_sets => true,
        .ptr_type_aligned, .ptr_type_sentinel, .ptr_type, .ptr_type_bit_range, .error_set_decl => true,
        .identifier => is_stable_name(r, r.tree.tokenSlice(r.tree.nodeMainToken(n))),
        .field_access => {
            const root = reader_pointer.root_of(r, n);
            if (r.tree.nodeTag(root) != .identifier) return false;
            const name = r.tree.tokenSlice(r.tree.nodeMainToken(root));
            return r.find(name) == null and !is_global_var(r, name);
        },
        else => {
            var two: [2]Node = undefined;
            return r.tree.fullContainerDecl(&two, n) != null;
        },
    };
}

fn is_stable_name(r: *Reader, name: []const u8) bool {
    if (r.find(name)) |l| return !l.is_var;
    return !is_global_var(r, name);
}

/// Whether the file has a `var` with this name outside each function.
fn is_global_var(r: *Reader, name: []const u8) bool {
    for (1..r.tree.nodes.len) |i| {
        const v = r.tree.fullVarDecl(@enumFromInt(i)) orelse continue;
        if (r.tree.tokenTag(v.ast.mut_token) != .keyword_var) continue;
        if (std.mem.eql(u8, r.tree.tokenSlice(v.ast.mut_token + 1), name)) return true;
    }
    return false;
}

/// Whether an expression names nothing of the function and never leaves it.
pub fn is_outside(r: *Reader, n: Node) bool {
    if (r.has_wait(n)) return false;
    for (r.tree.firstToken(n)..r.tree.lastToken(n) + 1) |i| {
        const t: Ast.TokenIndex = @intCast(i);
        switch (r.tree.tokenTag(t)) {
            .identifier => if (r.find(r.tree.tokenSlice(t)) != null) return false,
            .keyword_try, .keyword_return, .keyword_break, .keyword_continue => return false,
            else => {},
        }
    }
    return true;
}
