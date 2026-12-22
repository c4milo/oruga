//! The commit-message linter: Conventional Commits, by pepegrillo's default limits.
const std = @import("std");
const pepegrillo = @import("pepegrillo");

pub fn main(init: std.process.Init) !void {
    return pepegrillo.commit.main(init, .{
        .trailer_keys = &.{ "Signed-off-by", "Reviewed-by", "Refs", "Closes" },
    });
}
