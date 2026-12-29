const std = @import("std");
const oruga = @import("oruga");
const graph = @import("graph");
const world_module = @import("world");
const World = world_module.World;
const Error = world_module.Error;
const nodes_max = world_module.tasks_max;
const Node = graph.Node;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

test {
    _ = @import("graph_deadlock_test.zig");
}

/// Random nodes. Each one needs nodes that come before it in a random order. With cycles, it can need any node.
const Plan = struct {
    needs: [nodes_max][nodes_max]usize = undefined,
    nodes: [nodes_max]Node = undefined,
    count: usize,
    cycles: bool,

    fn draw(plan: *Plan, random: std.Random) void {
        var indexes: [nodes_max]usize = undefined;
        const order = indexes[0..plan.count];
        for (order, 0..) |*index, i| index.* = i;
        random.shuffle(usize, order);
        for (order, 0..) |index, at| {
            var count: usize = 0;
            for (if (plan.cycles) order else order[0..at]) |need| {
                if (random.uintLessThan(u32, if (plan.cycles) 8 else 3) != 0) continue;
                plan.needs[index][count] = need;
                count += 1;
            }
            plan.nodes[index] = .{ .index = index, .needs = plan.needs[index][0..count] };
        }
    }
};

/// Answers one task that runs, and says whether there was one.
fn answer_one(world: *World, random: std.Random) bool {
    const count = world.running();
    if (count == 0) return false;
    var skip = random.uintLessThan(usize, count);
    for (&world.tasks) |*task| {
        if (!task.runs()) continue;
        if (skip == 0) {
            task.answered = true;
            return true;
        }
        skip -= 1;
    }
    unreachable;
}

/// Each node must have started if, and only if, the nodes that it needs were created.
fn expect_started(world: *const World, plan: *const Plan) !void {
    for (plan.nodes[0..plan.count], world.tasks[0..plan.count]) |node, task| {
        const ready = for (node.needs) |need| {
            const needed = world.tasks[need];
            if (!needed.ended or needed.fails) break false;
        } else true;
        try expectEqual(@intFromBool(ready), task.starts);
    }
}

fn expect_no_start(before: *const World, after: *const World) !void {
    for (before.tasks, after.tasks) |old, new| try expectEqual(old.starts, new.starts);
}

/// Runs a plan with one poll after each answer, and a stop after `stop_at` answers.
fn run_plan(seed: u64, cycles: bool, stop_at: ?usize) !void {
    errdefer std.debug.print("seed {d}, cycles {}, stop at {any}\n", .{ seed, cycles, stop_at });
    var prng: std.Random.DefaultPrng = .init(seed);
    const random = prng.random();
    var plan: Plan = .{ .count = random.uintAtMost(usize, nodes_max), .cycles = cycles };
    plan.draw(random);
    var world: World = .{};
    for (&world.tasks) |*task| task.fails = random.uintLessThan(u32, 8) == 0;

    var call = graph.apply(&world, plan.nodes[0..plan.count]);
    var at_stop: ?World = null;
    const result = for (0..nodes_max + 2) |answers| {
        if (call.wait_poll()) |result| break result;
        if (at_stop == null) try expect_started(&world, &plan);
        if (stop_at == answers) {
            call.wait_stop();
            at_stop = world;
            for (world.tasks) |task| try expectEqual(task.runs(), task.stopped);
        }
        // With no task that runs, nothing but the stop could let the call go on.
        try expect(answer_one(&world, random) or at_stop != null);
    } else return error.NoResult;
    try expectEqual(0, world.running());
    if (at_stop) |before| {
        try expect_no_start(&before, &world);
        return expectEqual(error.Stopped, result);
    }
    try expect_started(&world, &plan);
    try expectEqual(expected_result(&world, &plan), result);
}

/// Whether a node can never end, because it waits for itself or for another such node.
fn has_deadlock(world: *const World, plan: *const Plan) bool {
    var ended: [nodes_max]bool = @splat(false);
    // Each pass finds one more node that ends, or finds none.
    for (0..plan.count) |_| for (plan.nodes[0..plan.count]) |node| {
        ended[node.index] = can_end(world, node, &ended);
    };
    return std.mem.indexOfScalar(bool, ended[0..plan.count], false) != null;
}

/// A node waits for its needs in order, and ends early when one of them failed.
fn can_end(world: *const World, node: Node, ended: *const [nodes_max]bool) bool {
    for (node.needs) |need| {
        if (!ended[need]) return false;
        if (world.tasks[need].fails or world.tasks[need].starts == 0) return true;
    }
    return true;
}

fn expected_result(world: *const World, plan: *const Plan) Error!usize {
    if (has_deadlock(world, plan)) return error.Deadlock;
    var total: usize = 0;
    for (world.tasks[0..plan.count], 0..) |task, i| {
        if (task.fails or task.starts == 0) return error.Down;
        total += i;
    }
    return total;
}

/// Functions that run the nodes of one plan together. The loop polls each one separately.
const Parts = struct {
    created: [nodes_max]oruga.Promise(Error!usize) = @splat(.{}),
    calls: [3]oruga.Call(graph.apply_part) = undefined,
    results: [3]?Error!void = @splat(null),

    fn start(parts: *Parts, world: *World, nodes: []const Node, random: std.Random) !void {
        var from: usize = 0;
        for (&parts.calls, 0..) |*call, i| {
            const to = if (i == 2) nodes.len else random.intRangeAtMost(usize, from, nodes.len);
            call.* = graph.apply_part(world, nodes[from..to], parts.created[from..to], &parts.created);
            from = to;
        }
        parts.poll();
    }

    fn poll(parts: *Parts) void {
        for (&parts.calls, &parts.results) |*call, *result| {
            if (result.* == null) result.* = call.wait_poll();
        }
    }

    fn has_deadlock_error(parts: *const Parts) !bool {
        return for (parts.results) |result| {
            const err = if (result orelse return error.NoResult) |_| continue else |err| err;
            if (err == error.Deadlock) break true;
        } else false;
    }
};

/// Runs a plan in three functions. The loop polls all of them after each answer, until nothing can change.
fn run_parts(seed: u64) !void {
    errdefer std.debug.print("seed {d}, in parts\n", .{seed});
    var prng: std.Random.DefaultPrng = .init(seed);
    const random = prng.random();
    var plan: Plan = .{ .count = random.uintAtMost(usize, nodes_max), .cycles = seed % 2 == 0 };
    plan.draw(random);
    var world: World = .{};
    for (&world.tasks) |*task| task.fails = random.uintLessThan(u32, 8) == 0;

    var parts: Parts = .{};
    try parts.start(&world, plan.nodes[0..plan.count], random);
    for (0..nodes_max + 1) |_| {
        for (0..nodes_max + 2) |_| parts.poll();
        try expect_started(&world, &plan);
        if (!answer_one(&world, random)) break;
    }
    try expectEqual(has_deadlock(&world, &plan), try parts.has_deadlock_error());
}

test "functions that the loop polls separately end, with error.Deadlock when their calls wait for each other" {
    for (0..2000) |seed| try run_parts(seed);
}

test "each call starts with the answer that it waited for, and none starts that needs a failed one" {
    for (0..2000) |seed| try run_plan(seed, false, null);
}

test "all gives error.Deadlock when calls can only wait for each other, and the others run first" {
    for (0..2000) |seed| try run_plan(seed, true, null);
}

test "a stop ends each call that runs, and no other one starts" {
    for (0..500) |seed| for (0..nodes_max) |stop_at| try run_plan(seed, seed % 2 == 0, stop_at);
}

test "an all that is stopped before its first poll starts no call" {
    var world: World = .{};
    var creates = [_]@TypeOf(world.create(0)){world.create(0)};
    var created: [1]oruga.Promise(Error!usize) = @splat(.{});
    var at_once = oruga.all(&creates, &created);
    at_once.wait_stop();
    try expectEqual(error.Stopped, at_once.wait_poll().?);
    try expectEqual(0, world.tasks[0].starts);
    try expect(!world.tasks[0].stopped);
}

test "a promise that an inner all keeps lets a call of the outer all go on" {
    var world: World = .{};
    var call = graph.groups(&world, .{ .{ .index = 0, .needs = &.{1} }, .{ .index = 1 }, .{ .index = 2 } });
    try expectEqual(null, call.wait_poll());
    world.tasks[1].answered = true;
    try expectEqual(null, call.wait_poll());
    try expectEqual(1, world.tasks[0].starts);
    world.tasks[0].answered = true;
    world.tasks[2].answered = true;
    try call.wait_poll().?;
}

test "all gives the error of the first call in the slice that failed, and keeps each result" {
    const Result = error{ First, Last }!u32;
    const Pending = struct {
        polls: u32,
        result: Result,
        pub const WaitResult = Result;
        pub const waits_for_promise = false;
        pub fn wait_poll(pending: *@This()) ?WaitResult {
            // It must not be polled or stopped again after its result.
            std.debug.assert(pending.polls > 0);
            pending.polls -= 1;
            return if (pending.polls == 0) pending.result else null;
        }
        pub fn wait_stop(pending: *@This()) void {
            std.debug.assert(pending.polls > 0);
        }
    };
    var calls = [_]Pending{
        .{ .polls = 1, .result = 7 },
        .{ .polls = 5, .result = error.First },
        .{ .polls = 1, .result = error.Last },
    };
    var promises: [calls.len]oruga.Promise(Result) = @splat(.{});
    var pending = oruga.all(&calls, &promises);
    const result = for (0..5) |_| {
        if (pending.wait_poll()) |result| break result;
        pending.wait_stop();
    } else return error.NoResult;
    try expectEqual(error.First, result);
    try expectEqual(7, promises[0].result.?);
    try expectEqual(error.Last, promises[2].result.?);
}

test "a defer can wait for several calls, also after a stop" {
    var world: World = .{};
    var call = graph.create_in_defer(&world);
    try expectEqual(null, call.wait_poll());
    call.wait_stop();
    world.tasks[0].answered = true;
    try expectEqual(null, call.wait_poll());
    try expectEqual(2, world.running());
    world.tasks[1].answered = true;
    try expectEqual(null, call.wait_poll());
    world.tasks[2].answered = true;
    try expectEqual(error.Stopped, call.wait_poll().?);
    try expect(!world.tasks[1].stopped and !world.tasks[2].stopped);
}

test "a call whose frame waits only in a defer compiles in an all" {
    var world: World = .{};
    var calls = [_]oruga.Call(graph.create_only_in_defer){graph.create_only_in_defer(&world)};
    var results: [1]oruga.Promise(Error!void) = @splat(.{});
    var at_once = oruga.all(&calls, &results);
    try expectEqual(null, at_once.wait_poll());
    world.tasks[0].answered = true;
    try at_once.wait_poll().?;
}

test "a function can wait for a promise that an all of another function runs" {
    var world: World = .{};
    var creates = [_]@TypeOf(world.create(0)){world.create(1)};
    var first: [1]oruga.Promise(Error!usize) = @splat(.{});
    var creating = oruga.all(&creates, &first);
    try expectEqual(null, creating.wait_poll());

    const second: oruga.Promise(Error!usize) = .{ .result = 2 };
    var alone = graph.read(&first[0], &second);
    var calls = [_]oruga.Call(graph.read){graph.read(&first[0], &second)};
    var results: [1]oruga.Promise(Error!usize) = @splat(.{});
    var at_once = oruga.all(&calls, &results);
    try expectEqual(null, alone.wait_poll());
    try expectEqual(null, at_once.wait_poll());

    // A copy of a promise whose call runs never gets the result.
    const copy = first[0];
    world.tasks[1].answered = true;
    try creating.wait_poll().?;
    var lost = graph.read(&copy, &second);
    try expectEqual(error.Deadlock, lost.wait_poll().?);
    try expectEqual(231, alone.wait_poll().?);
    try at_once.wait_poll().?;
    try expectEqual(231, results[0].result.?);
}

test "all of no calls ends at once" {
    var world: World = .{};
    var call = graph.apply(&world, &.{});
    try expectEqual(0, call.wait_poll().?);
}

test "a function can wait for a struct whose fields depend on that function" {
    var call = graph.depth(2);
    try expectEqual(3, try call.wait_poll().?);

    var calls = [_]graph.Sized{.{ .result = 4 }};
    var results: [1]oruga.Promise(graph.SizedError!u32) = @splat(.{});
    var at_once = graph.depth_at_once(&calls, &results);
    try at_once.wait_poll().?;
    try expectEqual(4, try results[0].result.?);
}
