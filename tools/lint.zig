//! The rules on files: a source file stays at or under 500 lines, a document renders on
//! GitHub as written, and a name is a standard term. The rules are pepegrillo's, and this file holds their configuration.
const std = @import("std");
const pepegrillo = @import("pepegrillo");
const rules = pepegrillo.lint.rules;

const file_length = rules.file_length.Rule(.{
    .scope = .{ .extensions = &.{".zig"}, .include_directories = &.{ "build", "examples", "src", "test", "tools" } },
    .lines_max = 500,
    .message_suffix = "; split the file",
});

const markdown = rules.markdown.Rule(.{
    .scope = .{ .extensions = &.{".md"} },
    .pseudo_list_item = true,
    .pseudo_list_letters = .any,
    .pseudo_list_column = .first,
    .fence_language = true,
    .table_columns = true,
    .trailing_whitespace = true,
    .messages = .{
        .pseudo_list_item = "bare \"{[marker]s}\" folds into the paragraph above on GitHub",
        .fence_language = "fenced code block opened with no language",
        .table_columns = "table row holds {[columns]d} columns; its header holds {[header_columns]d}",
        .trailing_whitespace = "trailing whitespace",
    },
});

/// A name uses the term that programmers already know, such as `idle_timeout_ns` and not `silence_ns`.
const standard_terms = rules.standard_terms.Rule(.{ .scope = .{ .extensions = &.{".zig"} } });

pub fn main(init: std.process.Init) !void {
    return pepegrillo.lint.Linter(.{ file_length, markdown, standard_terms }).main(init);
}
