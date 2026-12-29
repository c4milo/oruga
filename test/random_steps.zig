//! What the random handlers call: steps that end after some polls, choices, and a log.
//!
//! `await` here is the plain reading of a wait, with a model of a stop. So a test compares a
//! source and its machine for each stop too, and not only for each failure.
const std = @import("std");

pub const Failure = error{ Down, Bad, Stopped };

/// The choices of one run. It then answers `false`, 0 or a failure alone, so each loop ends.
const fuel_max = 60;

/// Whether a deferred statement waits. A stop does not cut such a wait.
pub const Place = enum { body, cleanup };

pub const Ctx = struct {
    gpa: std.mem.Allocator,
    seed: u64,
    /// The polls that each step takes, and the poll at which the stop comes.
    polls: u32,
    stop_at: u32,
    out: std.ArrayList(u8) = .empty,
    fuel: u32 = fuel_max,
    pending: u32 = 0,
    running: u32 = 0,
    totals: [3]u64 = @splat(0),
    // The plain reading alone uses these two.
    is_stopped: bool = false,
    shields: u32 = 0,

    pub fn log(c: *Ctx, what: anytype) void {
        c.out.print(c.gpa, "{any};", .{what}) catch unreachable;
    }

    /// The next choice, below `limit`.
    pub fn pick(c: *Ctx, limit: u32) u32 {
        if (c.fuel == 0) return 0;
        c.fuel -= 1;
        return @intCast(std.hash.int(c.seed +% c.fuel) % limit);
    }

    pub fn flip(c: *Ctx) bool {
        return c.pick(2) == 1;
    }

    fn see_stop(c: *Ctx) bool {
        const is_new = !c.is_stopped and c.pending >= c.stop_at;
        c.is_stopped = c.is_stopped or is_new;
        return is_new;
    }

    /// One poll of a step: whether it has ended.
    fn poll(c: *Ctx, id: u32, left: *?u32) bool {
        if (left.* == null) {
            c.log(id);
            c.running += 1;
            left.* = c.polls;
        }
        if (left.*.? > 0) {
            left.*.? -= 1;
            c.pending += 1;
            return false;
        }
        c.running -= 1;
        return true;
    }

    fn is_cut(c: *const Ctx, place: Place) bool {
        return c.is_stopped and place == .body and c.shields == 0;
    }
};

pub fn Step(comptime T: type) type {
    return struct {
        c: *Ctx,
        id: u32,
        value: T,
        place: Place,
        left: ?u32 = null,

        const Self = @This();
        pub const WaitResult = Failure!T;
        pub const waits_for_promise = false;

        pub fn wait_poll(s: *Self) ?WaitResult {
            if (!s.c.poll(s.id, &s.left)) return null;
            return if (s.c.pick(4) == 1) error.Down else s.value;
        }

        pub fn wait_stop(s: *Self) void {
            s.c.log("stop");
        }

        fn run(s: *Self) WaitResult {
            return run_step(s);
        }
    };
}

/// A step that reads its list only when it ends.
const Sum = struct {
    items: []const u64,
    step: Step(u64),
    c: *Ctx,
    place: Place,

    pub const WaitResult = Failure!u64;
    pub const waits_for_promise = false;

    pub fn wait_poll(s: *Sum) ?WaitResult {
        const answer = s.step.wait_poll() orelse return null;
        var total = answer catch |err| return err;
        for (s.items) |n| total = total *% 3 +% n;
        return total;
    }

    pub fn wait_stop(s: *Sum) void {
        s.step.wait_stop();
    }

    fn run(s: *Sum) WaitResult {
        return run_step(s);
    }
};

pub fn sum(c: *Ctx, place: Place, id: u32, items: []const u64) Sum {
    return .{ .items = items, .step = number(c, place, id), .c = c, .place = place };
}

pub fn same(n: u64) u64 {
    return n;
}

/// Logs three numbers and gives one.
pub fn join(c: *Ctx, numbers: [3]u64) u64 {
    c.log(numbers);
    return numbers[0] +% numbers[1] *% 5 +% numbers[2] *% 7;
}

/// Polls a step to its end, with the stop where it comes.
fn run_step(s: anytype) @TypeOf(s.*).WaitResult {
    _ = s.c.see_stop();
    if (s.c.is_cut(s.place)) return error.Stopped;
    const value = while (true) {
        if (s.wait_poll()) |v| break v;
        if (s.c.see_stop() and s.c.is_cut(s.place)) s.wait_stop();
    };
    return if (s.c.is_cut(s.place)) error.Stopped else value;
}

/// A handler that has not started: the plain reading of a frame.
fn Call(comptime F: type) type {
    return struct {
        c: *Ctx,
        f: *const F,
        place: Place,

        pub const WaitResult = Failure!u64;

        fn run(s: *@This()) WaitResult {
            _ = s.c.see_stop();
            if (s.c.is_cut(s.place)) return error.Stopped;
            s.c.shields += @intFromBool(s.place == .cleanup);
            const value = s.f(s.c);
            s.c.shields -= @intFromBool(s.place == .cleanup);
            return if (s.c.is_cut(s.place)) error.Stopped else value;
        }
    };
}

fn Called(comptime F: type) type {
    const Result = @typeInfo(F).@"fn".return_type.?;
    return if (@typeInfo(Result) == .error_union) Call(F) else Result;
}

/// Another handler: its frame in a generated file, and a call that has not run in a source.
pub fn call(c: *Ctx, place: Place, comptime f: anytype) Called(@TypeOf(f)) {
    if (Called(@TypeOf(f)) == Call(@TypeOf(f))) return .{ .c = c, .f = f, .place = place };
    return f(c);
}

pub fn number(c: *Ctx, place: Place, id: u32) Step(u64) {
    return .{ .c = c, .id = id, .value = c.pick(100), .place = place };
}

pub fn mark(c: *Ctx, place: Place, id: u32) Step(void) {
    return .{ .c = c, .id = id, .value = {}, .place = place };
}

pub fn await(pending: anytype) @TypeOf(pending).WaitResult {
    var p = pending;
    return p.run();
}
