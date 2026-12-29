//! Functions that wait for a promise in a `defer` or an `errdefer`. Zig must refuse each one.
const oruga = @import("oruga");
const await = oruga.await;
const Error = error{ Down, Stopped, Deadlock };
const Promise = oruga.Promise(Error!u32);

fn read(promise: *const Promise) Error!u32 {
    return try await(promise);
}

fn in_a_defer(promise: *const Promise) Error!void {
    defer _ = await(promise) catch 0;
    _ = try await(promise);
}

fn in_an_errdefer(promise: *const Promise) Error!void {
    errdefer _ = await(promise) catch 0;
    _ = try await(promise);
}

fn in_a_call(promise: *const Promise) Error!void {
    defer _ = await(read(promise)) catch 0;
    _ = try await(promise);
}

fn in_calls_at_once(promise: *const Promise) Error!void {
    var calls = [_]oruga.Call(read){read(promise)};
    var results: [1]Promise = @splat(.{});
    // The calls of this `all` wait for a promise.
    defer await(oruga.all(&calls, &results)) catch {};
    _ = try await(promise);
}

/// A union written by hand that runs a call. It says whether that call waits for a promise.
const Boxed = union(enum) {
    read: oruga.Call(read),

    pub const WaitResult = Error!u32;
    pub const waits_for_promise = oruga.has_promise_wait(oruga.Call(read));

    pub fn wait_poll(boxed: *Boxed) ?WaitResult {
        return boxed.read.wait_poll();
    }

    pub fn wait_stop(boxed: *Boxed) void {
        boxed.read.wait_stop();
    }
};

fn in_a_union(promise: *const Promise) Error!void {
    defer _ = await(Boxed{ .read = read(promise) }) catch 0;
    _ = try await(promise);
}

/// Makes Zig read the pieces of a function. One mistake ends one block, so each has its own.
fn poll(function: anytype) void {
    _ = &@typeInfo(@TypeOf(function)).@"fn".return_type.?.wait_poll;
}

comptime {
    poll(in_a_defer);
}
comptime {
    poll(in_an_errdefer);
}
comptime {
    poll(in_a_call);
}
comptime {
    poll(in_calls_at_once);
}
comptime {
    poll(in_a_union);
}
