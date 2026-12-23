//! Finds what Zig refuses in a source before it knows any type, such as a name that nothing
//! declares or a local that nothing uses. It prints them as Zig does, with the source's lines.
const std = @import("std");
const Ast = std.zig.Ast;

/// The errors of `tree`, which can also hold an error of syntax.
pub fn find(gpa: std.mem.Allocator, tree: Ast, path: []const u8) !std.zig.ErrorBundle {
    var errors: std.zig.ErrorBundle.Wip = undefined;
    try errors.init(gpa);
    const zir = try std.zig.AstGen.generate(gpa, tree);
    if (zir.hasCompileErrors()) try errors.addZirErrorMessages(zir, tree, tree.source, path);
    return errors.toOwnedBundle("");
}

/// Prints the errors of `tree`, and returns whether it has one.
pub fn report(gpa: std.mem.Allocator, io: std.Io, tree: Ast, path: []const u8) !bool {
    const errors = try find(gpa, tree, path);
    if (errors.errorMessageCount() == 0) return false;
    try errors.renderToStderr(io, .{}, .auto);
    return true;
}
