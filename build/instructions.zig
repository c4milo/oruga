//! `zig build instructions` and `zig build instructions-rewrite`: how many instructions a call of
//! each function of `bench/handlers.zig` takes (tools/instructions.zig). Both need valgrind, on
//! x86-64 Linux: `bench/instructions.zon` names that target.
const std = @import("std");
const tests = @import("tests.zig");

/// `program` is the generator. `zig build test` builds the counted program, so it stays correct
/// on a machine with no valgrind.
pub fn add(b: *std.Build, program: *std.Build.Step.Compile, test_step: *std.Build.Step) void {
    const check = b.step("instructions", "Hold each call to the instructions it took (x86-64 Linux, valgrind)");
    const rewrite = b.step("instructions-rewrite", "Write bench/instructions.zon again (x86-64 Linux, valgrind)");
    const dependency = b.lazyDependency("pepegrillo", .{}) orelse return;

    // The architecture's baseline CPU, so that each machine counts the same code.
    const target = b.resolveTargetQuery(.{ .cpu_model = .baseline });
    const counted = module(b, "bench/call_count.zig", target);
    const database = module(b, "bench/database.zig", target);
    const handlers = b.createModule(.{
        .root_source_file = tests.run_generator(b, program, b.path("bench/handlers.zig")),
        .target = target,
        .optimize = .ReleaseSafe,
    });
    handlers.addImport("oruga", module(b, "src/oruga.zig", target));
    handlers.addImport("database", database);
    counted.addImport("handlers", handlers);
    counted.addImport("database", database);
    const call_count = b.addExecutable(.{ .name = "call_count", .root_module = counted });
    test_step.dependOn(&call_count.step);

    const tool = module(b, "tools/instructions.zig", target);
    tool.addImport("pepegrillo", dependency.module("pepegrillo"));
    const counter = b.addExecutable(.{ .name = "instructions", .root_module = tool });
    for ([_]*std.Build.Step{ check, rewrite }) |step| {
        const run = b.addRunArtifact(counter);
        if (step == rewrite) run.addArg("--rewrite");
        run.addArtifactArg(call_count);
        run.setCwd(b.path("."));
        // The build does not track the file of counts, so each run counts again.
        run.has_side_effects = true;
        step.dependOn(&run.step);
    }
}

fn module(b: *std.Build, path: []const u8, target: std.Build.ResolvedTarget) *std.Build.Module {
    return b.createModule(.{ .root_source_file = b.path(path), .target = target, .optimize = .ReleaseSafe });
}
