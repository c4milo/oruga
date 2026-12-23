//! The tests of oruga, and the options that they take:
//!
//! - `-Dseed=<n>` writes other random handlers;
//! - `-Dvectors=<file>` hands the core's test another set of vectors, such as the full one of
//!   `lake env lean --run Vectors.lean full`.
const std = @import("std");
const error_tests = @import("error_tests.zig");
const instructions = @import("instructions.zig");

pub const Options = struct {
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    runtime: *std.Build.Module,
    program: *std.Build.Step.Compile,
};

pub fn add(b: *std.Build, options: Options) void {
    const test_step = b.step("test", "Run the tests");
    const vectors = b.option([]const u8, "vectors", "Another file of vectors for the core's test");
    const core_test = b.createModule(.{ .root_source_file = b.path("src/generator/lower_test.zig"), .target = options.target, .optimize = options.optimize });
    const vectors_file: std.Build.LazyPath = if (vectors) |path| .{ .cwd_relative = path } else b.path("src/generator/lower_vectors.txt");
    core_test.addAnonymousImport("vectors", .{ .root_source_file = vectors_file });
    add_test(b, test_step, core_test);
    add_test(b, test_step, b.createModule(.{ .root_source_file = b.path("src/generator/read_back.zig"), .target = options.target, .optimize = options.optimize }));

    const database = b.createModule(.{ .root_source_file = b.path("test/database.zig"), .target = options.target, .optimize = options.optimize });
    for ([_][]const u8{ "report", "shapes", "order" }) |name| add_pair(b, test_step, .{
        .name = name,
        .source = b.path(b.fmt("test/{s}.zig", .{name})),
        .calls = "database",
        .calls_module = database,
        .runtime = options.runtime,
        .program = options.program,
    });

    // Random handlers: `-Dseed=<n>` writes others.
    const seed = b.option(u64, "seed", "The seed of the random handlers of the tests") orelse 0;
    const writer = b.addExecutable(.{ .name = "random_source", .root_module = b.createModule(.{
        .root_source_file = b.path("test/random_source.zig"),
        .target = options.target,
        .optimize = options.optimize,
    }) });
    const write = b.addRunArtifact(writer);
    write.addArg(b.fmt("{d}", .{seed}));
    const steps = b.createModule(.{ .root_source_file = b.path("test/random_steps.zig"), .target = options.target, .optimize = options.optimize });
    add_pair(b, test_step, .{ .name = "random", .source = write.addOutputFileArg("random.zig"), .calls = "steps", .calls_module = steps, .runtime = options.runtime, .program = options.program });

    error_tests.add(b, test_step, options.program);
    instructions.add(b, options.program, test_step);
}

pub fn run_generator(b: *std.Build, program: *std.Build.Step.Compile, source: std.Build.LazyPath) std.Build.LazyPath {
    const run = b.addRunArtifact(program);
    run.addFileArg(source);
    const out = run.addOutputFileArg("handlers.zig");
    // The name that errors give to the source: short, as in the errors of Zig.
    switch (source) {
        .src_path => |path| run.addArg(path.sub_path),
        .dependency => |path| run.addArg(path.sub_path),
        .generated, .cwd_relative => {},
    }
    return out;
}

const Pair = struct {
    name: []const u8,
    source: std.Build.LazyPath,
    /// The module that the handlers call.
    calls: []const u8,
    calls_module: *std.Build.Module,
    runtime: *std.Build.Module,
    program: *std.Build.Step.Compile,
};

/// Adds test/<name>_test.zig, which compares a source, `<name>_source`, and its machines, `<name>`.
fn add_pair(b: *std.Build, step: *std.Build.Step, pair: Pair) void {
    const target = pair.runtime.resolved_target.?;
    const optimize = pair.runtime.optimize.?;
    const plain = b.createModule(.{ .root_source_file = pair.source, .target = target, .optimize = optimize });
    const generated = b.createModule(.{ .root_source_file = run_generator(b, pair.program, pair.source), .target = target, .optimize = optimize });
    const tests = b.createModule(.{ .root_source_file = b.path(b.fmt("test/{s}_test.zig", .{pair.name})), .target = target, .optimize = optimize });
    for ([_]*std.Build.Module{ plain, generated, tests }) |module| module.addImport(pair.calls, pair.calls_module);
    generated.addImport("oruga", pair.runtime);
    tests.addImport(b.fmt("{s}_source", .{pair.name}), plain);
    tests.addImport(pair.name, generated);
    add_test(b, step, tests);
}

fn add_test(b: *std.Build, step: *std.Build.Step, module: *std.Build.Module) void {
    step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = module })).step);
}
