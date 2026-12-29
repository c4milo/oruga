//! Deadlocks: `all` must find each one, and must report no other one.
const std = @import("std");
const oruga = @import("oruga");
const graph = @import("graph");
const world_module = @import("world");
const World = world_module.World;
const Error = world_module.Error;
const expectEqual = std.testing.expectEqual;

test "an inner all finds a deadlock of its own calls while another call runs" {
    var world: World = .{};
    var call = graph.groups(&world, .{ .{ .index = 0, .needs = &.{0} }, .{ .index = 1 }, .{ .index = 2 } });
    try expectEqual(null, call.wait_poll());
    try expectEqual(1, world.tasks[graph.after_deadlock].starts);
    try expectEqual(3, world.running());
    for (&world.tasks) |*task| task.answered = true;
    try expectEqual(error.Deadlock, call.wait_poll().?);
}

test "the outer all finds a deadlock between the calls of two inner ones" {
    var world: World = .{};
    var call = graph.groups(&world, .{ .{ .index = 0, .needs = &.{1} }, .{ .index = 1, .needs = &.{0} }, .{ .index = 2 } });
    try expectEqual(null, call.wait_poll());
    try expectEqual(1, world.running());
    world.tasks[2].answered = true;
    try expectEqual(error.Deadlock, call.wait_poll().?);
    try expectEqual(0, world.tasks[graph.after_deadlock].starts);
}

test "a wait for a promise that no all runs ends with error.Deadlock" {
    var world: World = .{};
    const lost: oruga.Promise(Error!usize) = .{};
    var alone = graph.read(&lost, &lost);
    try expectEqual(error.Deadlock, alone.wait_poll().?);

    var calls = [_]oruga.Call(graph.read){graph.read(&lost, &lost)};
    var results: [1]oruga.Promise(Error!usize) = @splat(.{});
    var at_once = oruga.all(&calls, &results);
    try expectEqual(error.Deadlock, at_once.wait_poll().?);

    var copied = graph.wait_for_copy(&world);
    try expectEqual(null, copied.wait_poll());
    world.tasks[0].answered = true;
    try expectEqual(error.Deadlock, copied.wait_poll().?);
}

/// Two functions that the loop polls separately. Each one has an `all` with one call.
const Pair = struct {
    world: World = .{},
    created: [2]oruga.Promise(Error!usize) = @splat(.{}),
    calls: [2]oruga.Call(graph.create_one) = undefined,

    /// Call 0 waits for a task and then for call 1. Call 1 waits for a task and then for `need`.
    fn start(pair: *Pair, need: *const oruga.Promise(Error!usize)) !void {
        for (&pair.calls, &pair.created, 0.., [_]*const oruga.Promise(Error!usize){ &pair.created[1], need }) |*call, *own, i, other| {
            call.* = graph.create_one(&pair.world, i, own, other);
            try expectEqual(null, call.wait_poll());
        }
    }

    fn answer(pair: *Pair, index: usize) ?Error!void {
        pair.world.tasks[index].answered = true;
        return pair.calls[index].wait_poll();
    }
};

test "all finds a deadlock with an all that the loop polls separately" {
    var pair: Pair = .{};
    try pair.start(&pair.created[0]);
    try expectEqual(null, pair.answer(0));
    try expectEqual(error.Deadlock, pair.answer(1).?);
    try expectEqual(error.Deadlock, pair.created[1].result.?);
    try expectEqual(error.Deadlock, pair.calls[0].wait_poll().?);
}

test "a wait for an all that the loop polls separately is no deadlock while that one can go on" {
    // Call 1 waits for a promise that has its result, so only its poll is missing.
    var pair: Pair = .{};
    var last: oruga.Promise(Error!usize) = .{ .result = 5 };
    try pair.start(&last);
    pair.world.tasks[1].answered = true;
    try expectEqual(null, pair.answer(0));
    try pair.calls[1].wait_poll().?;
    try pair.calls[0].wait_poll().?;
    try expectEqual(6, pair.created[0].result.?);

    // Call 0 leaves its wait at its next poll, because it was stopped.
    var stopped: Pair = .{};
    try stopped.start(&stopped.created[0]);
    try expectEqual(null, stopped.answer(0));
    stopped.calls[0].wait_stop();
    try expectEqual(null, stopped.answer(1));
    try expectEqual(error.Stopped, stopped.calls[0].wait_poll().?);
    try expectEqual(error.Stopped, stopped.calls[1].wait_poll().?);
}

test "a deadlock of the outer all reaches the promises of the inner ones" {
    var world: World = .{};
    var created: [2]oruga.Promise(Error!usize) = @splat(.{});
    var calls = [_]oruga.Call(graph.create_one){
        graph.create_one(&world, 0, &created[0], &created[1]),
        graph.create_one(&world, 1, &created[1], &created[0]),
    };
    var ended: [2]oruga.Promise(Error!void) = @splat(.{});
    var at_once = oruga.all(&calls, &ended);
    try expectEqual(null, at_once.wait_poll());
    for (world.tasks[0..2]) |*task| task.answered = true;
    try expectEqual(error.Deadlock, at_once.wait_poll().?);
    for (created) |promise| try expectEqual(error.Deadlock, promise.result.?);
}

test "a promise of a call that a deadlock stopped gives error.Deadlock" {
    // The call of the inner all waits for its own promise, and another call of the outer all waits for it too.
    var world: World = .{};
    var call = graph.groups(&world, .{ .{ .index = 0, .needs = &.{1} }, .{ .index = 1, .needs = &.{1} }, .{ .index = 2 } });
    try expectEqual(null, call.wait_poll());
    world.tasks[2].answered = true;
    try expectEqual(null, call.wait_poll());
    // Both groups got error.Deadlock.
    try expectEqual(1, world.tasks[graph.after_deadlock].starts);
    try expectEqual(1, world.tasks[graph.after_deadlock - 1].starts);
    world.tasks[graph.after_deadlock].answered = true;
    world.tasks[graph.after_deadlock - 1].answered = true;
    try expectEqual(error.Deadlock, call.wait_poll().?);
}

test "a call in its defer is in no deadlock" {
    var world: World = .{};
    const first: oruga.Promise(Error!usize) = .{ .result = 1 };
    var calls = [_]oruga.Call(graph.read_then_defer){graph.read_then_defer(&world, &first)};
    var results: [1]oruga.Promise(Error!usize) = @splat(.{});
    var at_once = oruga.all(&calls, &results);
    try expectEqual(null, at_once.wait_poll());
    world.tasks[0].answered = true;
    try at_once.wait_poll().?;
}

/// A type written by hand that can stop its own call after the first poll.
const Limited = struct {
    call: Read,
    is_over: bool,
    stops: u32 = 0,
    const Read = oruga.Call(graph.read_then_defer);

    pub const WaitResult = Error!usize;
    pub const waits_for_promise = oruga.has_promise_wait(Read);

    pub fn wait_poll(limited: *Limited) ?WaitResult {
        defer if (limited.is_over) limited.call.wait_stop();
        const result = limited.call.wait_poll() orelse return null;
        return if (limited.is_over) error.Down else result;
    }

    pub fn wait_stop(limited: *Limited) void {
        limited.stops += 1;
        limited.call.wait_stop();
    }

    pub fn wait_blocked(limited: *const Limited, group: *const oruga.Group) bool {
        return oruga.is_blocked(&limited.call, group);
    }
};

test "a call that its own type stopped is in no deadlock" {
    var world: World = .{};
    var results: [1]oruga.Promise(Error!usize) = @splat(.{});
    var calls = [_]Limited{.{ .call = graph.read_then_defer(&world, &results[0]), .is_over = true }};
    var at_once = oruga.all(&calls, &results);
    try expectEqual(null, at_once.wait_poll());
    try expectEqual(null, at_once.wait_poll());
    world.tasks[0].answered = true;
    try expectEqual(error.Down, at_once.wait_poll().?);
    try expectEqual(0, calls[0].stops);
}

test "a stop after a deadlock does not stop a call again" {
    var world: World = .{};
    var results: [1]oruga.Promise(Error!usize) = @splat(.{});
    var calls = [_]Limited{.{ .call = graph.read_then_defer(&world, &results[0]), .is_over = false }};
    var at_once = oruga.all(&calls, &results);
    try expectEqual(null, at_once.wait_poll());
    at_once.wait_stop();
    try expectEqual(1, calls[0].stops);
    world.tasks[0].answered = true;
    try expectEqual(error.Deadlock, at_once.wait_poll().?);
}

/// A type written by hand that polls a promise.
const Reader = struct {
    promise: *const oruga.Promise(Error!usize),
    stopped: bool = false,

    pub const WaitResult = Error!usize;
    pub const waits_for_promise = true;

    pub fn wait_poll(reader: *Reader) ?WaitResult {
        return if (reader.stopped) error.Stopped else reader.promise.wait_poll();
    }

    pub fn wait_stop(reader: *Reader) void {
        reader.stopped = true;
    }

    pub fn wait_blocked(reader: *const Reader, group: *const oruga.Group) bool {
        return oruga.is_blocked(&reader.promise, group);
    }
};

test "all finds a deadlock through a type that polls a promise" {
    var results: [1]oruga.Promise(Error!usize) = @splat(.{});
    var calls = [_]Reader{.{ .promise = &results[0] }};
    var at_once = oruga.all(&calls, &results);
    try expectEqual(error.Deadlock, at_once.wait_poll().?);
}

test "a wait for an all that the loop stopped is no deadlock" {
    var world: World = .{};
    var created: [1]oruga.Promise(Error!usize) = @splat(.{});
    var results: [1]oruga.Promise(Error!usize) = @splat(.{});
    var call = graph.create_one(&world, 0, &created[0], &results[0]);
    try expectEqual(null, call.wait_poll());
    var calls = [_]Reader{.{ .promise = &created[0] }};
    var at_once = oruga.all(&calls, &results);
    try expectEqual(null, at_once.wait_poll());

    at_once.wait_stop();
    world.tasks[0].answered = true;
    try expectEqual(null, call.wait_poll());
    try expectEqual(error.Stopped, at_once.wait_poll().?);
    try expectEqual(error.Stopped, call.wait_poll().?);
}
