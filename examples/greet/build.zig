//! Two calls of one handler share a thread. `zig build run` runs them.
const std = @import("std");
const oruga_build = @import("oruga");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const exe = b.addExecutable(.{ .name = "greet", .root_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    }) });
    const database = b.createModule(.{ .root_source_file = b.path("src/database.zig") });

    // The generator runs on the machine that builds, so it takes the target of the host.
    const oruga = b.dependency("oruga", .{ .target = b.graph.host });
    const handlers = b.createModule(.{
        .root_source_file = oruga_build.generate(b, oruga, b.path("src/handlers.zig")),
    });
    // What `src/handlers.zig` imports. The generated file can import modules, and no files.
    handlers.addImport("oruga", oruga.module("oruga"));
    handlers.addImport("database", database);

    exe.root_module.addImport("handlers", handlers);
    exe.root_module.addImport("database", database);
    b.installArtifact(exe);

    const run = b.addRunArtifact(exe);
    b.step("run", "Run two calls on one thread").dependOn(&run.step);
    const check = b.addRunArtifact(exe);
    check.expectStdOutEqual(@embedFile("expected.txt"));
    b.step("test", "Run them, and compare what they print").dependOn(&check.step);
}
