//! Build graph of oruga: the module `oruga`, which generated handlers import, and the generator.
//!
//! A program that depends on oruga calls `generate` of this file for each source with handlers
//! that wait, and makes a module of the file that it returns.
//!
//! `zig build test` runs the tests (build/tests.zig), and `zig build lint` the lint
//! (build/tools.zig).
const std = @import("std");
const tests = @import("build/tests.zig");
const tools = @import("build/tools.zig");

/// The generated file of `source`. `oruga` is the dependency, built for the host.
pub fn generate(b: *std.Build, oruga: *std.Build.Dependency, source: std.Build.LazyPath) std.Build.LazyPath {
    return tests.run_generator(b, oruga.artifact("oruga"), source);
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const runtime = b.addModule("oruga", .{ .root_source_file = b.path("src/oruga.zig"), .target = target, .optimize = optimize });
    const program = b.addExecutable(.{ .name = "oruga", .root_module = b.createModule(.{
        .root_source_file = b.path("src/generator/main.zig"),
        .target = target,
        .optimize = optimize,
    }) });
    b.installArtifact(program);
    if (b.pkg_hash.len != 0) return;
    tools.add(b);

    tests.add(b, .{
        .target = target,
        .optimize = optimize,
        .runtime = runtime,
        .program = program,
    });
}
