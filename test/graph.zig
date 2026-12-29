//! Functions that wait for several calls at once. `graph_test.zig` and `graph_deadlock_test.zig` run them.
const world_module = @import("world");
const oruga = @import("oruga");
const World = world_module.World;
const Error = world_module.Error;
const nodes_max = world_module.tasks_max;
const await = oruga.await;
const all = oruga.all;
const Call = oruga.Call;
const Promise = oruga.Promise;

pub const Node = struct {
    index: usize,
    needs: []const usize = &.{},
};

/// Creates each node as soon as the nodes that it needs are there. Gives the sum of the indexes of all nodes.
pub fn apply(world: *World, nodes: []const Node) Error!usize {
    var created: [nodes_max]Promise(Error!usize) = @splat(.{});
    var creates: [nodes_max]Call(create) = undefined;
    for (nodes, 0..) |node, i| creates[i] = create(world, node, &created);
    try await(all(creates[0..nodes.len], created[0..nodes.len]));
    var total: usize = 0;
    for (created[0..nodes.len]) |*promise| total += try await(promise);
    return total;
}

fn create(world: *World, node: Node, created: []const Promise(Error!usize)) Error!usize {
    for (node.needs) |need| _ = try await(&created[need]);
    return try await(world.create(node.index));
}

/// Creates two nodes at once when it ends, also after a stop.
pub fn create_in_defer(world: *World) Error!void {
    defer {
        var calls = [_]Call(create_alone){ create_alone(world, 1), create_alone(world, 2) };
        var created: [2]Promise(Error!usize) = @splat(.{});
        await(all(&calls, &created)) catch {};
    }
    _ = try await(world.create(0));
}

/// Waits only in a `defer`.
pub fn create_only_in_defer(world: *World) Error!void {
    defer _ = await(create_alone(world, 0)) catch 0;
}

fn create_alone(world: *World, index: usize) Error!usize {
    return try await(world.create(index));
}

/// Waits for promises where the generator finds the type of the result by itself.
pub fn read(first: *const Promise(Error!usize), second: *const Promise(Error!usize)) Error!usize {
    const kept = try await(first);
    const sum = try await(first) + try await(second);
    if (await(second)) |value| return kept + sum * 10 + value * 100 else |err| return err;
}

/// Copies a promise before its call ends, and waits for the copy.
pub fn wait_for_copy(world: *World) Error!usize {
    var created: [1]Promise(Error!usize) = @splat(.{});
    var creates = [_]Call(create_alone){create_alone(world, 0)};
    const copy = created[0];
    try await(all(&creates, &created));
    return try await(&copy);
}

/// Waits for a promise, and for a task in a `defer`.
pub fn read_then_defer(world: *World, first: *const Promise(Error!usize)) Error!usize {
    defer _ = await(create_alone(world, 0)) catch 0;
    return try await(first);
}

/// One of several functions that the loop polls separately. `created` holds the promises of the nodes of all of them.
pub fn apply_part(world: *World, nodes: []const Node, own: []Promise(Error!usize), created: []const Promise(Error!usize)) Error!void {
    var creates: [nodes_max]Call(create_later) = undefined;
    for (nodes, 0..) |node, i| creates[i] = create_later(world, node, created);
    try await(all(creates[0..nodes.len], own));
}

/// Creates a node, but not before each part has started.
fn create_later(world: *World, node: Node, created: []const Promise(Error!usize)) Error!usize {
    await(SecondPoll{});
    return try await(create(world, node, created));
}

/// Ends at its second poll.
const SecondPoll = struct {
    polled: bool = false,

    pub const WaitResult = void;
    pub const waits_for_promise = false;

    pub fn wait_poll(wait: *SecondPoll) ?void {
        defer wait.polled = true;
        return if (wait.polled) {} else null;
    }

    pub fn wait_stop(_: *SecondPoll) void {}
};

/// Runs one call that starts a task and then waits for `other`. Its result goes to `own`.
pub fn create_one(world: *World, index: usize, own: *Promise(Error!usize), other: *const Promise(Error!usize)) Error!void {
    var calls = [_]Call(create_before){create_before(world, index, other)};
    try await(all(&calls, own[0..1]));
}

fn create_before(world: *World, index: usize, other: *const Promise(Error!usize)) Error!usize {
    const created = try await(world.create(index));
    return created + try await(other);
}

/// Two groups at once: node 0 in the first one, and nodes 1 and 2 in the second one.
pub fn groups(world: *World, nodes: [3]Node) Error!void {
    var created: [3]Promise(Error!usize) = @splat(.{});
    var pair = [_]Call(group){
        group(world, nodes[0..1], created[0..1], &created),
        group(world, nodes[1..3], created[1..3], &created),
    };
    var ended: [2]Promise(Error!void) = @splat(.{});
    try await(all(&pair, &ended));
}

/// The task that a group starts after a deadlock, less the index of its first node.
pub const after_deadlock = nodes_max - 1;

fn group(world: *World, nodes: []const Node, own: []Promise(Error!usize), created: []const Promise(Error!usize)) Error!void {
    var creates: [nodes_max]Call(create) = undefined;
    for (nodes, 0..) |node, i| creates[i] = create(world, node, created);
    await(all(creates[0..nodes.len], own)) catch |err| {
        if (err == error.Deadlock) _ = try await(world.create(after_deadlock - nodes[0].index));
        return err;
    };
}

pub const SizedError = error{ Stopped, Deadlock };

/// `depth` and `depth_at_once` wait for this struct, and the default of `size` needs the frame of each one.
pub const Sized = struct {
    result: u32,
    size: usize = @sizeOf(Call(depth)) + @sizeOf(Call(depth_at_once)),

    pub const WaitResult = SizedError!u32;
    pub const waits_for_promise = false;

    pub fn wait_poll(sized: *Sized) ?WaitResult {
        return sized.result;
    }

    pub fn wait_stop(_: *Sized) void {}
};

fn make_sized(result: u32) Sized {
    return .{ .result = result };
}

pub fn depth(result: u32) SizedError!u32 {
    return 1 + try await(make_sized(result));
}

pub fn depth_at_once(calls: []Sized, results: []Promise(SizedError!u32)) SizedError!void {
    try await(all(calls, results));
}
