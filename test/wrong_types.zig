//! One mistake in each function, which Zig finds only in the generated file. The error of each
//! one must show the line of this file.
const await = @import("oruga").await;

const Op = struct {
    pub const WaitResult = error{Down}!u32;
    pub const waits_for_promise = false;
    pub fn wait_poll(_: *Op) ?WaitResult {
        return 1;
    }
    pub fn wait_stop(_: *Op) void {}
};

fn open(id: u32) Op {
    _ = id;
    return .{};
}

fn in_a_wait() !void {
    try await(open("one"));
}

fn in_a_local() !u32 {
    const answer: []const u8 = try await(open(1));
    return @intCast(answer.len);
}

fn in_a_type(first: Op.Missing) !void {
    try await(open(first));
}

fn in_a_statement() !u32 {
    const answer = try await(open(2));
    return @max(
        answer,
        // A comment before the mistake.
        answer.low, // And one beside it.
    );
}

fn in_a_return() !u32 {
    _ = try await(open(3));
    return "three";
}

fn with_no_return() !u32 {
    _ = try await(open(4));
}

/// This one does not wait.
fn plain() u32 {
    return "five";
}

/// Makes Zig read the pieces of a function. One mistake ends one block, so each has its own.
fn read(function: anytype) void {
    _ = &@typeInfo(@TypeOf(function)).@"fn".return_type.?.wait_poll;
}

comptime {
    read(in_a_wait);
}
comptime {
    read(in_a_local);
}
comptime {
    read(in_a_type);
}
comptime {
    read(in_a_statement);
}
comptime {
    read(in_a_return);
}
comptime {
    read(with_no_return);
}
comptime {
    read_plain();
}

fn read_plain() void {
    _ = &plain;
}
