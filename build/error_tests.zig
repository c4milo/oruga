//! The tests of the errors that a person sees: each one must name a line of the source.
const std = @import("std");
const tests = @import("tests.zig");

/// What oruga prints for test/refused.zig.
const refusals = [_][]const u8{
    "test/refused.zig:2:13: error: a function that waits returns an error union: a stop ends it with an error",
    "test/refused.zig:6:7: error: anytype cannot be a parameter of a function that waits",
    "test/refused.zig:9:10: error: a comptime parameter is not supported here",
    "test/refused.zig:13:9: error: await takes one thing to wait for",
    "test/refused.zig:16:15: error: a capture by pointer cannot live across a wait here",
    "test/refused.zig:20:9: error: an inline case cannot wait",
    "test/refused.zig:25:16: error: this capture cannot live across a wait",
    "test/refused.zig:29:5: error: a loop that waits cannot be inline or have an else",
    "test/refused.zig:32:5: error: a loop that waits cannot be inline or have an else",
    "test/refused.zig:35:5: error: one wait in a statement: give the first result a name",
    "test/refused.zig:38:5: error: Zig finds this place before the wait: give the result a name",
    "test/refused.zig:41:5: error: Zig reads this value before the wait: give the result a name",
    "test/refused.zig:44:5: error: the wait here is not what runs first: give its result a name",
    "test/refused.zig:47:5: error: errdefer with a capture is not supported yet",
    "test/refused.zig:51:5: error: a block with a label cannot hold a wait",
    "test/refused.zig:57:5: error: a comptime local cannot live in a frame",
    "test/refused.zig:61:29: error: put the wait after catch or orelse in a block",
    "test/refused.zig:66:9: error: a function inside a function that waits is not supported",
    "test/refused.zig:71:15: error: @This() inside a function that waits means the frame: name the type",
    "test/refused.zig:78:13: error: no loop to leave here",
};

/// What Zig prints for the generated file of test/wrong_types.zig, one for each function.
const wrong_types = [_][]const u8{
    "open(\"one\"); }) // test/wrong_types.zig:19\n",
    "_f.result = _e1; continue :_sw 2; }); // test/wrong_types.zig:23\n",
    "fn in_a_type(first: Op.Missing) in_a_type_frame { // test/wrong_types.zig:27\n",
    "_f.answer_2.low, // And one beside it. // test/wrong_types.zig:36\n",
    "\"three\"); // test/wrong_types.zig:42\n",
    "_s.end_of_body(WaitResult, &_f.result); // test/wrong_types.zig:47\n",
    "return \"five\"; // test/wrong_types.zig:51\n",
};

pub fn add(b: *std.Build, step: *std.Build.Step, program: *std.Build.Step.Compile) void {
    add_refusal(b, step, program, b.path("test/refused.zig"), "test/refused.zig", &refusals);
    add_refusal(b, step, program, b.path("test/unused.zig"), "test/unused.zig", &.{"test/unused.zig:5:11: error: unused local constant\n    const answer = try await(op);\n"});
    // `zig fmt` and the lint would refuse this one in `test/`.
    const no_syntax = b.addWriteFiles().add("no_syntax.zig", "fn unfinished() !void {\n    try await(op)\n}\n");
    add_refusal(b, step, program, no_syntax, "no_syntax.zig", &.{"no_syntax.zig:2:18: error: expected ';' after statement\n    try await(op)\n"});

    const generated = tests.run_generator(b, program, b.path("test/wrong_types.zig"));
    const compile = b.addSystemCommand(&.{ b.graph.zig_exe, "build-obj", "-fno-emit-bin", "--color", "off", "--dep", "oruga" });
    compile.addPrefixedFileArg("-Mroot=", generated);
    compile.addPrefixedFileArg("-Moruga=", b.path("src/oruga.zig"));
    expect(compile, &wrong_types);
    step.dependOn(&compile.step);
}

/// Runs oruga over a file that it must refuse with `messages`, which call the file `name`.
fn add_refusal(b: *std.Build, step: *std.Build.Step, program: *std.Build.Step.Compile, source: std.Build.LazyPath, name: []const u8, messages: []const []const u8) void {
    const run = b.addRunArtifact(program);
    run.addFileArg(source);
    _ = run.addOutputFileArg("handlers.zig");
    run.addArg(name);
    expect(run, messages);
    step.dependOn(&run.step);
}

fn expect(run: *std.Build.Step.Run, messages: []const []const u8) void {
    run.expectExitCode(1);
    for (messages) |message| run.addCheck(.{ .expect_stderr_match = message });
}
