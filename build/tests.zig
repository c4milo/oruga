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

    add_graph(b, test_step, options);
    add_long_function(b, test_step, options);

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

/// Adds test/graph_test.zig. It has no plain source to compare with: without oruga, no function runs
/// beside another one.
fn add_graph(b: *std.Build, step: *std.Build.Step, options: Options) void {
    const world = b.createModule(.{ .root_source_file = b.path("test/world.zig"), .target = options.target, .optimize = options.optimize });
    const graph = b.createModule(.{ .root_source_file = run_generator(b, options.program, b.path("test/graph.zig")), .target = options.target, .optimize = options.optimize });
    const tests = b.createModule(.{ .root_source_file = b.path("test/graph_test.zig"), .target = options.target, .optimize = options.optimize });
    for ([_]*std.Build.Module{ graph, tests }) |module| {
        module.addImport("oruga", options.runtime);
        module.addImport("world", world);
    }
    tests.addImport("graph", graph);
    add_test(b, step, tests);

    const panic = b.addExecutable(.{ .name = "promise_panic", .root_module = b.createModule(.{
        .root_source_file = b.path("test/promise_panic.zig"),
        .target = options.target,
        .optimize = options.optimize,
        .imports = &.{.{ .name = "oruga", .module = options.runtime }},
    }) });
    add_panic(b, step, panic, "count", "all needs one promise for each call");
    add_panic(b, step, panic, "again", "all needs new promises: an all used this one before");
}

/// Runs a program that must end with a panic of `message`.
fn add_panic(b: *std.Build, step: *std.Build.Step, program: *std.Build.Step.Compile, mistake: []const u8, message: []const u8) void {
    const run = b.addRunArtifact(program);
    run.addArg(mistake);
    run.addCheck(.{ .expect_stderr_match = message });
    run.addCheck(.{ .expect_term = .{ .signal = .ABRT } });
    step.dependOn(&run.step);
}

/// A function with 1,100 waits, and a function that waits for it in a `defer`. By default, Zig
/// allows 1,000 branches at compile time in a function, so a wait must not use one.
const long_function =
    \\const oruga = @import("oruga");
    \\const await = oruga.await;
    \\const Error = error{Stopped};
    \\const WaitError = error{ Stopped, Deadlock };
    \\const One = struct {
    \\    pub const WaitResult = Error!u32;
    \\    pub const waits_for_promise = false;
    \\    pub fn wait_poll(_: *One) ?WaitResult {
    \\        return 1;
    \\    }
    \\    pub fn wait_stop(_: *One) void {}
    \\};
    \\fn long() Error!void {
    \\
++ "    _ = try await(One{});\n" ** 1100 ++
    \\}
    \\fn in_a_defer(sum: *u32) Error!void {
    \\    defer await(long()) catch {};
    \\    sum.* += try await(One{});
    \\}
    \\fn long_with_promise(promise: *const oruga.Promise(WaitError!u32)) WaitError!u32 {
    \\
++ "    _ = try await(promise);\n" ** 1100 ++
    \\    return 1;
    \\}
    \\test "a function can wait 1,100 times for a promise, in an all" {
    \\    var results: [1]oruga.Promise(WaitError!u32) = @splat(.{});
    \\    var calls = [_]oruga.Call(long_with_promise){long_with_promise(&results[0])};
    \\    var at_once = oruga.all(&calls, &results);
    \\    try @import("std").testing.expectEqual(error.Deadlock, at_once.wait_poll().?);
    \\}
    \\test "a function can have 1,100 waits" {
    \\    var sum: u32 = 0;
    \\    var call = in_a_defer(&sum);
    \\    try call.wait_poll().?;
    \\    try @import("std").testing.expectEqual(1, sum);
    \\}
    \\
;

fn add_long_function(b: *std.Build, step: *std.Build.Step, options: Options) void {
    const source = b.addWriteFiles().add("long_function.zig", long_function);
    // Always Debug: the limit is the same in each mode, and LLVM takes much longer.
    const module = b.createModule(.{ .root_source_file = run_generator(b, options.program, source), .target = options.target, .optimize = .Debug });
    module.addImport("oruga", options.runtime);
    add_test(b, step, module);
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
