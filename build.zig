//! Build graph of oruga: the module `oruga`, which generated handlers import, and the generator.
//!
//! A program that depends on oruga calls `generate` of this file for each source with handlers
//! that wait, and makes a module of the file that it returns.
//!
//! `zig build test` runs the tests. `-Dvectors=<file>` hands the core's test another set of
//! vectors, such as the full one of `lake env lean --run Vectors.lean full`.
const std = @import("std");

/// The generated file of `source`. `oruga` is the dependency, built for the host.
pub fn generate(b: *std.Build, oruga: *std.Build.Dependency, source: std.Build.LazyPath) std.Build.LazyPath {
    return run_generator(b, oruga.artifact("oruga"), source);
}

fn run_generator(b: *std.Build, program: *std.Build.Step.Compile, source: std.Build.LazyPath) std.Build.LazyPath {
    const run = b.addRunArtifact(program);
    run.addFileArg(source);
    return run.addOutputFileArg("handlers.zig");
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

    const test_step = b.step("test", "Run the tests");
    const vectors = b.option([]const u8, "vectors", "Another file of vectors for the core's test");
    const core_test = b.createModule(.{ .root_source_file = b.path("src/generator/lower_test.zig"), .target = target, .optimize = optimize });
    const vectors_file: std.Build.LazyPath = if (vectors) |path| .{ .cwd_relative = path } else b.path("src/generator/lower_vectors.txt");
    core_test.addAnonymousImport("vectors", .{ .root_source_file = vectors_file });
    add_test(b, test_step, core_test);

    const database = b.createModule(.{ .root_source_file = b.path("test/database.zig"), .target = target, .optimize = optimize });
    for ([_][]const u8{ "report", "shapes" }) |name| {
        const source = b.path(b.fmt("test/{s}.zig", .{name}));
        const plain = b.createModule(.{ .root_source_file = source, .target = target, .optimize = optimize });
        const generated = b.createModule(.{ .root_source_file = run_generator(b, program, source), .target = target, .optimize = optimize });
        const tests = b.createModule(.{ .root_source_file = b.path(b.fmt("test/{s}_test.zig", .{name})), .target = target, .optimize = optimize });
        for ([_]*std.Build.Module{ plain, generated, tests }) |module| module.addImport("database", database);
        generated.addImport("oruga", runtime);
        tests.addImport(b.fmt("{s}_source", .{name}), plain);
        tests.addImport(name, generated);
        add_test(b, test_step, tests);
    }
}

fn add_test(b: *std.Build, step: *std.Build.Step, module: *std.Build.Module) void {
    step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = module })).step);
}
