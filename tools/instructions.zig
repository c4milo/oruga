//! `zig build instructions`: holds each function of `bench/handlers.zig` to the instructions that
//! one call took when `bench/instructions.zon` was written. A busy machine does not move a count,
//! as it moves a time, so the count can fail a commit.
//!
//! It is pepegrillo's `instructions` tool, which counts under valgrind's cachegrind, on Linux.
const std = @import("std");
const pepegrillo = @import("pepegrillo");

/// 2%, in thousandths.
const threshold_per_mille = 20;

const cases = [_]pepegrillo.instructions.Case{
    .{ .name = "calls", .arguments = &.{ "calls", "0" } },
    .{ .name = "calls-paused", .arguments = &.{ "calls", "1" } },
    .{ .name = "while", .arguments = &.{ "while_loop", "0" } },
    .{ .name = "while-paused", .arguments = &.{ "while_loop", "1" } },
    .{ .name = "for", .arguments = &.{ "for_loop", "0" } },
    .{ .name = "for-paused", .arguments = &.{ "for_loop", "1" } },
    .{ .name = "choice-paused", .arguments = &.{ "choice", "1" } },
    .{ .name = "expression-paused", .arguments = &.{ "expression", "1" } },
};

pub fn main(init: std.process.Init) !void {
    return pepegrillo.instructions.main(init, .{ .cases = &cases, .threshold_per_mille = threshold_per_mille });
}
