//! The developer tools of oruga, built on pepegrillo, which is a lazy package. `build.zig` calls
//! `add` only when oruga is the root of the build, so a project that depends on oruga never
//! fetches pepegrillo.
//!
//! - `zig build lint`: the cognitive complexity score, the file length and the Markdown rules;
//! - `zig build lint-commits`: the commit messages that this branch adds to `origin/main`.
const std = @import("std");

/// Never raise it: split the function.
const cognitive_complexity_max = "15";
const source_paths = [_][]const u8{ "build", "examples/greet/src", "src", "test", "tools" };
const source_files = [_][]const u8{ "build.zig", "examples/greet/build.zig" };
const document_paths = [_][]const u8{ "README.md", "CONTRIBUTING.md", "REVIEW.md", "SECURITY.md", "CODE_OF_CONDUCT.md", ".github/pull_request_template.md" };

/// One `if` over the limit: five nested ones score 15, and the last scores 1. The scorer must
/// refuse it, so a lint that checks nothing fails the build.
const canary_source =
    \\pub fn canary(a: bool, b: bool, c: bool) u32 {
    \\    if (a) {
    \\        if (b) {
    \\            if (c) {
    \\                if (a) {
    \\                    if (b) return 5;
    \\                }
    \\            }
    \\        }
    \\    }
    \\    if (c) return 1;
    \\    return 0;
    \\}
    \\
;
const canary_report = "scored 16 (max 15)";

pub fn add(b: *std.Build) void {
    std.debug.assert(b.pkg_hash.len == 0);
    const lint = b.step("lint", "Check the complexity, the file lengths, the documents and the format");
    const commits = b.step("lint-commits", "Check the commit messages that this branch adds");
    const dependency = b.lazyDependency("pepegrillo", .{}) orelse return;
    const pepegrillo = dependency.module("pepegrillo");

    const scorer = tool(b, pepegrillo, "cognitive_complexity", "tools/cognitive_complexity.zig");
    const score = b.addRunArtifact(scorer);
    score.addArgs(&.{ "--max", cognitive_complexity_max });
    for (source_files) |path| score.addFileArg(b.path(path));
    for (source_paths) |path| score.addDirectoryArg(b.path(path));
    lint.dependOn(&score.step);

    const canary = b.addRunArtifact(scorer);
    canary.addArgs(&.{ "--max", cognitive_complexity_max });
    canary.addFileArg(b.addWriteFiles().add("canary.zig", canary_source));
    canary.expectExitCode(1);
    canary.addCheck(.{ .expect_stdout_match = canary_report });
    lint.dependOn(&canary.step);

    const rules = b.addRunArtifact(tool(b, pepegrillo, "lint", "tools/lint.zig"));
    for (source_paths) |path| rules.addDirectoryArg(b.path(path));
    for (document_paths) |path| rules.addFileArg(b.path(path));
    lint.dependOn(&rules.step);
    lint.dependOn(&b.addFmt(.{ .paths = &(source_paths ++ source_files), .check = true }).step);

    // The lint compiles this tool too, because a clone with no `origin/main` cannot run it.
    const commit_lint = tool(b, pepegrillo, "commit_lint", "tools/commit_lint.zig");
    lint.dependOn(&commit_lint.step);
    const messages = b.addRunArtifact(commit_lint);
    messages.addArgs(&.{ "--range", "origin/main..HEAD" });
    commits.dependOn(&messages.step);
}

fn tool(b: *std.Build, pepegrillo: *std.Build.Module, name: []const u8, root: []const u8) *std.Build.Step.Compile {
    const module = b.createModule(.{ .root_source_file = b.path(root), .target = b.graph.host, .optimize = .Debug });
    module.addImport("pepegrillo", pepegrillo);
    return b.addExecutable(.{ .name = name, .root_module = module });
}
