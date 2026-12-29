//! Waits for several calls at once: `all` runs them, and a `Promise` keeps the result of each one.
const std = @import("std");

/// How many promises got a result on this thread. `All` compares it before and after it polls, because
/// an `all` inside a call can also give a promise its result.
threadlocal var resolved_count: usize = 0;

/// The group of the innermost `all` that this thread polls now. Null outside of each `all`.
threadlocal var polled_group: ?*Group = null;

/// The calls that one `all` runs. A `wait_blocked` written by hand gets one and gives it to `is_blocked`. The fields
/// are for oruga alone.
pub const Group = struct {
    /// The group with the call that runs this `all`. Null when no other `all` runs it.
    outer: ?*Group = null,
    stopped: bool = false,
    /// Whether it was stopped because of a deadlock.
    deadlocked: bool = false,
    /// `All.wait_blocked`, for a group of any type.
    wait_blocked: *const fn (group: *const Group) bool,
    /// The search for a deadlock that reached this group last.
    search: usize = 0,
    /// The group that the same search reads after this one.
    search_next: ?*Group = null,

    /// Whether `group` is `ancestor`, or a call of `ancestor` runs it.
    fn is_in(group: *const Group, ancestor: *const Group) bool {
        // Bounded: each group is inside a frame of the next one.
        var at: ?*const Group = group;
        while (at) |g| : (at = g.outer) if (g == ancestor) return true;
        return false;
    }

    /// Whether the group, or one that runs it, was stopped because of a deadlock.
    fn is_in_deadlock(group: *const Group) bool {
        var at: ?*const Group = group;
        while (at) |g| : (at = g.outer) if (g.deadlocked) return true;
        return false;
    }

    fn outermost(group: *Group) *Group {
        var at = group;
        while (at.outer) |outer| at = outer;
        return at;
    }
};

/// Finds a deadlock. It reads the group of the `all` that is polled, and then each group whose promises the
/// calls of the groups before it wait for. Each group is read once.
const Search = struct {
    /// The number of this search. A group whose `search` equals it was already added.
    threadlocal var count: usize = 0;
    /// The last group that this search has to read.
    threadlocal var last: *Group = undefined;

    /// Whether no call of `group` can go on, because each one waits for a promise that no call can give.
    fn run(group: *Group) bool {
        count +%= 1;
        last = group;
        add(group);
        var at: ?*Group = group;
        while (at) |g| : (at = g.search_next) if (!g.wait_blocked(g)) return false;
        return true;
    }

    fn add(group: *Group) void {
        if (group.search == count) return;
        group.search = count;
        last.search_next = group;
        last = group;
        // This comes last, because the first group is its own `last`.
        group.search_next = null;
    }
};

/// The result of a call that `all` runs. `T` is what the call gives, such as `Error!Id`.
///
/// Any number of functions can wait for it, with `await(&promise)`. Each one gets the same result,
/// also after the call has ended. The promise must stay in its place until they have it.
/// Only `all` gives a promise its result. When no `all` runs the promise, a wait for it ends with
/// `error.Deadlock`. Inside an `all`, the outermost `all` finds that, and stops its calls.
pub fn Promise(comptime T: type) type {
    return struct {
        const Self = @This();
        pub const WaitResult = WithWaitErrors(T);

        /// Null until the call ends.
        result: ?WaitResult = null,
        /// The group of the `all` that runs the call. Null until it starts.
        group: ?*Group = null,
        /// Where the promise was when the call started. A copy has another address.
        place: ?*const Self = null,

        /// Says that a call of `group` gives the result.
        fn start(promise: *Self, group: *Group) void {
            if (promise.group != null or promise.result != null) @panic("all needs new promises: an all used this one before");
            promise.group = group;
            promise.place = promise;
        }

        fn resolve(promise: *Self, result: WaitResult) void {
            std.debug.assert(promise.result == null);
            promise.result = if (is_deadlock(result, promise.group.?)) error.Deadlock else result;
            resolved_count +%= 1;
        }

        /// Marks a promise. A function can wait for a pointer to one, and for no other pointer.
        pub const is_promise = true;

        pub fn wait_poll(promise: *const Self) ?WaitResult {
            if (promise.result) |result| return result;
            return if (is_lost(promise.runner())) error.Deadlock else null;
        }

        /// The group that gives the result. A copy has none.
        fn runner(promise: *const Self) ?*Group {
            return if (promise.place == promise) promise.group else null;
        }

        pub fn wait_blocked(promise: *const Self, group: *const Group) bool {
            return promise.result == null and is_runner_blocked(promise.runner(), group);
        }

        /// Does nothing. After a stop, a function leaves its wait for a promise at its next poll. This does not
        /// stop the call that gives the result.
        pub fn wait_stop(_: *const Self) void {}
    };
}

/// T with the errors that can end a wait for it: a stop gives `error.Stopped`. A deadlock, or a promise
/// that no `all` runs, gives `error.Deadlock`.
fn WithWaitErrors(comptime T: type) type {
    return switch (@typeInfo(T)) {
        .error_union => |info| (info.error_set || WaitError)!info.payload,
        else => WaitError!T,
    };
}

const WaitError = error{ Stopped, Deadlock };

/// Whether a call ended because a deadlock stopped it. Whoever waits for its promise did not stop it, and
/// must see the reason.
fn is_deadlock(result: anytype, group: *const Group) bool {
    return if (result) |_| false else |err| err == error.Stopped and group.is_in_deadlock();
}

/// Whether `pending` waits for a promise that only calls in the same deadlock could give. It gives false when
/// `pending` waits for anything else, such as a database. Only a `wait_blocked` calls it, with the group that
/// it got.
pub fn is_blocked(pending: anytype, group: *const Group) bool {
    const T = @TypeOf(pending.*);
    if (comptime is_promise_address(T)) return pending.*.wait_blocked(group);
    if (@hasDecl(T, "wait_blocked")) return pending.wait_blocked(group);
    if (comptime has_promise_wait(T)) @compileError(@typeName(T) ++ " waits for a promise, so it needs wait_blocked: see 'Make a thing to wait for' in the README of oruga");
    return false;
}

/// Whether a T waits for a promise, itself or in a call that it runs. A pointer to a promise does. A struct
/// or a union must say it with the public declaration `waits_for_promise`.
pub fn has_promise_wait(comptime T: type) bool {
    if (is_promise_address(T)) return true;
    return switch (@typeInfo(T)) {
        .@"struct", .@"union" => if (@hasDecl(T, "waits_for_promise")) T.waits_for_promise else refuse_undeclared(T),
        else => false,
    };
}

fn refuse_undeclared(comptime T: type) noreturn {
    @compileError(@typeName(T) ++ " must declare waits_for_promise. It is false for a type that runs no call and polls no promise: see 'Make a thing to wait for' in the README of oruga");
}

/// Whether a wait for a promise of `runner` ends with `error.Deadlock` at once, because no `all` runs the promise.
/// Inside an `all`, the outermost one finds that, because one of its calls can still start that `all`.
fn is_lost(runner: ?*Group) bool {
    return polled_group == null and runner == null;
}

/// Whether `runner` can give a result only through calls that wait for promises. For an `all` inside another one,
/// only the calls of `group` count. For the outermost `all`, calls of other groups count too, and this adds their
/// group to the search, which then says whether that group can go on. With no `runner`, only the outermost `all`
/// is blocked, because another call can still start the `all` that gives the result.
fn is_runner_blocked(runner: ?*Group, group: *const Group) bool {
    const inner = group.outer != null;
    const running = runner orelse return !inner;
    if (inner) return running.is_in(group);
    Search.add(running.outermost());
    return true;
}

/// Whether a T is a pointer to a promise. Refuses any other pointer, and a promise itself, because a copy
/// made before the call ends never gets the result.
pub fn is_promise_address(comptime T: type) bool {
    if (is_promise(T)) @compileError("await takes the address of a promise, such as &created[i], and not a copy");
    if (@typeInfo(T) != .pointer) return false;
    if (@typeInfo(T).pointer.size == .one and is_promise(@typeInfo(T).pointer.child)) return true;
    @compileError("await takes a call or the address of a promise, and not another pointer: write await(call), and not await(&call)");
}

fn is_promise(comptime T: type) bool {
    return @typeInfo(T) == .@"struct" and @hasDecl(T, "is_promise");
}

/// The type of a call of `function`, for a variable that holds one.
pub fn Call(comptime function: anytype) type {
    return @typeInfo(@TypeOf(function)).@"fn".return_type.?;
}

/// Runs `calls` until each one has ended, and keeps the result of `calls[i]` in `promises[i]`.
///
/// Both are slices of the same length, and each promise is new: anything else is a panic. All the calls
/// have the same type: they are calls of one function, or values of one type written by hand. Nothing in
/// the slices may move until the wait ends.
///
/// The wait ends when each call has ended, also after one fails. It then gives the error of the
/// first call in the slice that failed, whichever failed first.
///
/// When the calls that have not ended can only wait for each other, none can go on. Then `all` stops them, and
/// gives `error.Deadlock`. Some of these calls can belong to another `all`, also to one that your loop polls separately.
pub fn all(calls: anytype, promises: anytype) All(std.meta.Elem(@TypeOf(calls)), std.meta.Elem(@TypeOf(promises))) {
    if (calls.len != promises.len) @panic("all needs one promise for each call");
    return .{ .calls = calls, .promises = promises };
}

fn All(comptime Pending: type, comptime PromiseType: type) type {
    // This check reads no `@typeInfo(Pending)`, for the reason that `WaitResult` in oruga.zig gives.
    if (@hasDecl(Pending, "is_promise")) @compileError("all runs calls, and a promise is not a call: wait for each one with await(&promise)");
    return struct {
        calls: []Pending,
        promises: []PromiseType,
        group: Group = .{ .wait_blocked = group_blocked },
        started: bool = false,

        const Self = @This();
        pub const WaitResult = @typeInfo(PromiseType.WaitResult).error_union.error_set!void;
        pub const waits_for_promise = has_promise_wait(Pending);

        pub fn wait_poll(w: *Self) ?WaitResult {
            w.group.outer = polled_group;
            polled_group = &w.group;
            defer polled_group = w.group.outer;
            if (!w.started) start_each(w.promises, &w.group);
            w.started = true;
            return poll_until_quiet(w);
        }

        pub fn wait_stop(w: *Self) void {
            // The loop can stop calls that a deadlock stopped already.
            if (w.group.stopped) return;
            w.group.stopped = true;
            if (w.started) stop_each(w.calls, w.promises);
        }

        /// Whether each call that has not ended is blocked, as `is_blocked` says. After a stop, a call that
        /// waits for a promise ends at its next poll.
        pub fn wait_blocked(w: *const Self, group: *const Group) bool {
            return waits_for_promise and !w.group.stopped and each_blocked(w.calls, w.promises, group);
        }

        fn group_blocked(group: *const Group) bool {
            const w: *const Self = @alignCast(@fieldParentPtr("group", group));
            return w.wait_blocked(group);
        }
    };
}

/// A result can let a call go on that comes earlier in the slice. So when a poll gave a result, this polls
/// once more each call that has not ended. Bounded: a promise gets one result, and the calls are stopped
/// for a deadlock once.
fn poll_until_quiet(w: anytype) ?@TypeOf(w.*).WaitResult {
    while (true) {
        const resolved_before = resolved_count;
        const ended = poll_each(w.calls, w.promises);
        if (ended) return if (w.group.deadlocked) error.Deadlock else first_error(@TypeOf(w.*).WaitResult, w.promises);
        if (resolved_count == resolved_before and !stop_deadlock(w)) return null;
    }
}

/// Stops the calls if none of them can go on, and says whether it did so now.
fn stop_deadlock(w: anytype) bool {
    if (!@TypeOf(w.*).waits_for_promise or !Search.run(&w.group)) return false;
    w.group.deadlocked = true;
    w.wait_stop();
    return true;
}

/// After a stop, no call starts, and each promise gets `error.Stopped`.
fn start_each(promises: anytype, group: *Group) void {
    for (promises) |*promise| {
        promise.start(group);
        if (group.stopped) promise.resolve(error.Stopped);
    }
}

fn stop_each(calls: anytype, promises: anytype) void {
    for (calls, promises) |*call, *promise|
        if (promise.result == null) call.wait_stop();
}

fn each_blocked(calls: anytype, promises: anytype, group: *const Group) bool {
    for (calls, promises) |*call, *promise|
        if (promise.result == null and !is_blocked(call, group)) return false;
    return true;
}

fn first_error(comptime Result: type, promises: anytype) Result {
    for (promises) |*promise| _ = try promise.result.?;
}

/// Polls each call that has not ended, and says whether all of them have ended now.
fn poll_each(calls: anytype, promises: anytype) bool {
    var all_ended = true;
    for (calls, promises) |*call, *promise| {
        if (promise.result != null) continue;
        if (call.wait_poll()) |result| promise.resolve(result) else all_ended = false;
    }
    return all_ended;
}
