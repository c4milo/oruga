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
    "test/refused.zig:29:5: error: a comptime local cannot live in a frame",
    "test/refused.zig:34:9: error: a function inside a function that waits is not supported",
    "test/refused.zig:39:15: error: @This() inside a function that waits means the frame: name the type",
    "test/refused.zig:46:13: error: no loop to leave here",
    "test/refused.zig:51:5: error: several names on the left side are not supported here: give the value one name",
    "test/refused.zig:55:5: error: a switch with a label cannot hold a wait",
    "test/refused.zig:61:5: error: an inline loop cannot wait",
    "test/refused.zig:64:5: error: an inline loop cannot wait",
    "test/refused.zig:67:9: error: this expression cannot hold a wait: give the result of the wait a name",
    "test/refused.zig:73:27: error: a wait can outlive this value: give it a name and a type",
};

/// What Zig prints for the generated file of test/wrong_types.zig, one for each function.
const wrong_types = [_][]const u8{
    "open(\"one\"); }) // test/wrong_types.zig:20\n",
    "_f.result = _e2; continue :_sw 2; }); // test/wrong_types.zig:24\n",
    "fn in_a_type(first: Op.Missing) in_a_type_frame { // test/wrong_types.zig:28\n",
    "_f.answer_1.low, // And one beside it. // test/wrong_types.zig:37\n",
    "\"three\"); // test/wrong_types.zig:43\n",
    "_s.end_of_body(WaitResult, &_f.result); // test/wrong_types.zig:48\n",
    "return \"five\"; // test/wrong_types.zig:52\n",
};

/// What Zig prints for the generated file of test/promise_in_defer.zig.
const promises_in_defer = [_][]const u8{
    "error: a defer or an errdefer cannot wait for a promise, and neither can a function that it waits for: wait before it, and keep the result\n",
    "test/promise_in_defer.zig:12\n",
    "test/promise_in_defer.zig:17\n",
    "test/promise_in_defer.zig:22\n",
    "test/promise_in_defer.zig:30\n",
    "test/promise_in_defer.zig:51\n",
};

/// What Zig prints for the generated file of test/promise_misuse.zig.
const promise_misuses = [_][]const u8{
    "error: await takes the address of a promise, such as &created[i], and not a copy\n",
    "test/promise_misuse.zig:9\n",
    "error: all runs calls, and a promise is not a call: wait for each one with await(&promise)\n",
    "test/promise_misuse.zig:15\n",
    "error: await takes a call or the address of a promise, and not another pointer: write await(call), and not await(&call)\n",
    "test/promise_misuse.zig:20\n",
    "error: a loop with |*item| needs a slice or the address of an array: write for (&items) |*item|\n",
    "test/promise_misuse.zig:24\n",
    "handlers.Boxed waits for a promise, so it needs wait_blocked: see 'Make a thing to wait for' in the README of oruga\n",
    "handlers.Silent must declare waits_for_promise. It is false for a type that runs no call and polls no promise: see 'Make a thing to wait for' in the README of oruga\n",
    "test/promise_misuse.zig:59\n",
    "test/promise_misuse.zig:63\n",
};

pub fn add(b: *std.Build, step: *std.Build.Step, program: *std.Build.Step.Compile) void {
    add_refusal(b, step, program, b.path("test/refused.zig"), "test/refused.zig", &refusals);
    add_refusal(b, step, program, b.path("test/unused.zig"), "test/unused.zig", &.{"test/unused.zig:5:11: error: unused local constant\n    const answer = try await(op);\n"});
    // `zig fmt` and the lint would refuse this one in `test/`.
    const no_syntax = b.addWriteFiles().add("no_syntax.zig", "fn unfinished() !void {\n    try await(op)\n}\n");
    add_refusal(b, step, program, no_syntax, "no_syntax.zig", &.{"no_syntax.zig:2:18: error: expected ';' after statement\n    try await(op)\n"});

    add_compile_error(b, step, program, "test/wrong_types.zig", &wrong_types);
    add_compile_error(b, step, program, "test/promise_in_defer.zig", &promises_in_defer);
    add_compile_error(b, step, program, "test/promise_misuse.zig", &promise_misuses);
}

/// Compiles what oruga writes for `path`. Zig must refuse it with `messages`.
fn add_compile_error(b: *std.Build, step: *std.Build.Step, program: *std.Build.Step.Compile, path: []const u8, messages: []const []const u8) void {
    const generated = tests.run_generator(b, program, b.path(path));
    const compile = b.addSystemCommand(&.{ b.graph.zig_exe, "build-obj", "-fno-emit-bin", "--color", "off", "--dep", "oruga" });
    compile.addPrefixedFileArg("-Mroot=", generated);
    compile.addPrefixedFileArg("-Moruga=", b.path("src/oruga.zig"));
    compile.addFileInput(b.path("src/promise.zig"));
    expect(compile, messages);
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
