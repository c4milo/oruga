//! Says which line of the source each generated line came from, in a comment at its end.
//! Zig prints the whole line under a compile error, so the error shows where to look:
//!
//!     _f.w = .{ .w0 = _f.db_1.opne() }; // src/greet.zig:7
const std = @import("std");
const reader = @import("reader.zig");
const Tok = std.zig.Ast.TokenIndex;
const Reader = reader.Reader;

const Out = std.ArrayList(u8);

/// The comment for the line that holds the end of token `t`.
pub fn mark(r: *Reader, t: Tok) ![]const u8 {
    const line = std.sort.lowerBound(u32, r.line_ends, r.tree.tokenStart(t), order) + 1;
    return r.fmt(" // {s}:{d}", .{ r.path, line });
}

fn order(wanted: u32, at: u32) std.math.Order {
    return std.math.order(wanted, at);
}

/// Where each line of a file ends.
pub fn find_ends(gpa: std.mem.Allocator, source: []const u8) ![]const u32 {
    var ends: std.ArrayList(u32) = .empty;
    for (source, 0..) |byte, i| if (byte == '\n') try ends.append(gpa, @intCast(i));
    return ends.items;
}

/// Whether the text of a token goes on to the end of its line, so that a comment after it
/// becomes a part of it.
pub fn takes_line(tag: std.zig.Token.Tag) bool {
    return switch (tag) {
        .multiline_string_literal_line, .doc_comment, .container_doc_comment => true,
        else => false,
    };
}

/// Writes what is between token `t` and the next one. A line that ends there gets its comment.
pub fn put_gap(r: *Reader, out: *Out, t: Tok) !void {
    const tree = r.tree;
    const start = tree.tokenStart(t) + tree.tokenSlice(t).len;
    const gap = tree.source[start..tree.tokenStart(t + 1)];
    const line_end = std.mem.indexOfScalar(u8, gap, '\n') orelse return out.appendSlice(r.gpa, gap);
    const text = std.mem.trimEnd(u8, gap[0..line_end], "\r");
    try out.appendSlice(r.gpa, text);
    if (!takes_line(tree.tokenTag(t))) try out.appendSlice(r.gpa, try mark(r, t));
    // The lines after the first hold comments alone.
    try out.appendSlice(r.gpa, gap[line_end..]);
}

/// Copies tokens `first` up to `end`, which no function that waits holds.
pub fn put_tokens(r: *Reader, out: *Out, first: Tok, end: Tok) !void {
    for (first..end) |i| {
        const t: Tok = @intCast(i);
        try out.appendSlice(r.gpa, r.tree.tokenSlice(t));
        try put_gap(r, out, t);
    }
}
