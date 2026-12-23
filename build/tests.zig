//! The tests of oruga, and the options that they take:
//!
//! - `-Dseed=<n>` writes other random handlers;
//! - `-Dvectors=<file>` hands the core's test another set of vectors, such as the full one of
//!   `lake env lean --run Vectors.lean full`.
const std = @import("std");

pub const Options = struct {
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    runtime: *std.Build.Module,
    program: *std.Build.Step.Compile,
};

/// What oruga prints for test/refused.zig.
const refusals = [_][]const u8{
    "refused.zig:2:13: error: a function that waits returns an error union: a stop ends it with an error",
    "refused.zig:6:7: error: anytype cannot be a parameter of a function that waits",
    "refused.zig:9:10: error: a comptime parameter is not supported here",
    "refused.zig:13:9: error: await takes one thing to wait for",
    "refused.zig:16:15: error: a capture by pointer cannot live across a wait here",
    "refused.zig:20:9: error: an inline case cannot wait",
    "refused.zig:25:16: error: this capture cannot live across a wait",
    "refused.zig:29:5: error: a loop that waits cannot be inline or have an else",
    "refused.zig:32:5: error: a loop that waits cannot be inline or have an else",
    "refused.zig:35:5: error: one wait in a statement: give the first result a name",
    "refused.zig:38:5: error: Zig finds this place before the wait: give the result a name",
    "refused.zig:41:5: error: Zig reads this value before the wait: give the result a name",
    "refused.zig:44:5: error: the wait here is not what runs first: give its result a name",
    "refused.zig:47:5: error: errdefer with a capture is not supported yet",
    "refused.zig:51:5: error: a block with a label cannot hold a wait",
    "refused.zig:57:5: error: a comptime local cannot live in a frame",
    "refused.zig:61:29: error: put the wait after catch or orelse in a block",
    "refused.zig:66:9: error: a function inside a function that waits is not supported",
    "refused.zig:71:15: error: @This() inside a function that waits means the frame: name the type",
    "refused.zig:78:13: error: no loop to leave here",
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
    for ([_][]const u8{ "report", "shapes" }) |name| add_pair(b, test_step, .{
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

    const refused = b.addRunArtifact(options.program);
    refused.addFileArg(b.path("test/refused.zig"));
    _ = refused.addOutputFileArg("handlers.zig");
    refused.expectExitCode(1);
    for (refusals) |message| refused.addCheck(.{ .expect_stderr_match = message });
    test_step.dependOn(&refused.step);
}

pub fn run_generator(b: *std.Build, program: *std.Build.Step.Compile, source: std.Build.LazyPath) std.Build.LazyPath {
    const run = b.addRunArtifact(program);
    run.addFileArg(source);
    return run.addOutputFileArg("handlers.zig");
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
