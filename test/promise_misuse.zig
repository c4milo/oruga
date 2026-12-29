//! Functions that Zig must refuse. They wait for a copy of a promise, a pointer to a call, or items of a copied
//! array. Others give `all` promises as its calls, or wait for a type that lacks one of its declarations.
const oruga = @import("oruga");
const await = oruga.await;
const Error = error{ Down, Stopped, Deadlock };
const Promise = oruga.Promise(Error!u32);

fn wait_for_a_copy(promise: Promise) Error!u32 {
    return try await(promise);
}

fn wait_for_promises_as_calls(promises: *[2]Promise) Error!void {
    var results: [2]Promise = @splat(.{});
    // Each call of this `all` is a promise.
    try await(oruga.all(promises, &results));
}

fn wait_for_a_pointer_to_a_call(promise: *const Promise) Error!void {
    var call = wait_for_a_promise(promise);
    defer _ = await(&call) catch 0;
}

fn wait_for_copies_in_a_loop(world: *const struct { promises: [2]Promise }) Error!void {
    for (world.promises) |*promise| _ = try await(promise);
}

/// It says that it waits for a promise, and has no `wait_blocked`.
const Boxed = struct {
    call: oruga.Call(wait_for_a_promise),

    pub const WaitResult = Error!u32;
    pub const waits_for_promise = true;

    pub fn wait_poll(boxed: *Boxed) ?WaitResult {
        return boxed.call.wait_poll();
    }

    pub fn wait_stop(boxed: *Boxed) void {
        boxed.call.wait_stop();
    }
};

fn wait_for_a_type_without_wait_blocked(calls: []Boxed, results: []Promise) Error!void {
    try await(oruga.all(calls, results));
}

/// It does not say whether it waits for a promise.
const Silent = struct {
    pub const WaitResult = Error!u32;

    pub fn wait_poll(_: *Silent) ?WaitResult {
        return 1;
    }

    pub fn wait_stop(_: *Silent) void {}
};

fn wait_in_a_defer_for_a_type_that_does_not_say() Error!void {
    defer _ = await(Silent{}) catch 0;
}

fn call_a_type_that_does_not_say() Error!u32 {
    return try await(Silent{});
}

fn wait_for_calls_of_a_type_that_does_not_say(calls: []oruga.Call(call_a_type_that_does_not_say), results: []Promise) Error!void {
    try await(oruga.all(calls, results));
}

fn wait_for_a_promise(promise: *const Promise) Error!u32 {
    return try await(promise);
}

/// Makes Zig read the pieces of a function. One mistake ends one block, so each has its own.
fn poll(function: anytype) void {
    _ = &@typeInfo(@TypeOf(function)).@"fn".return_type.?.wait_poll;
}

comptime {
    poll(wait_for_a_copy);
}
comptime {
    poll(wait_for_promises_as_calls);
}
comptime {
    poll(wait_for_a_pointer_to_a_call);
}
comptime {
    poll(wait_for_copies_in_a_loop);
}
comptime {
    poll(wait_for_a_type_without_wait_blocked);
}
comptime {
    poll(wait_in_a_defer_for_a_type_that_does_not_say);
}
comptime {
    poll(wait_for_calls_of_a_type_that_does_not_say);
}
