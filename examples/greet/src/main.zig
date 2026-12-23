//! An event loop in its smallest form: at each tick, poll each call that has not ended.
const std = @import("std");
const Database = @import("database").Database;
const greet = @import("handlers").greet;

pub fn main(init: std.process.Init) !void {
    var buffer: [256]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(init.io, &buffer);
    const out = &stdout.interface;

    var db: Database = .{};
    // A call of a generated handler runs nothing yet: it gives a struct that holds the arguments.
    var calls = .{ greet(&db, 0), greet(&db, 1), greet(&db, 2) };
    var done = [_]bool{false} ** calls.len;

    // Bounded: a call waits three times, so each one ends by tick 3.
    while (db.now <= 3) : (db.now += 1) {
        inline for (&calls, &done, 0..) |*call, *ended, id| {
            if (!ended.*) ended.* = try step(out, db.now, id, call);
        }
    }
    try out.flush();
}

/// Polls one call, prints what it gave, and returns whether it has ended.
fn step(out: *std.Io.Writer, now: u32, id: usize, call: anytype) !bool {
    const result = call.wait_poll() orelse {
        try out.print("tick {d}: call {d} waits\n", .{ now, id });
        return false;
    };
    if (result) |name| {
        try out.print("tick {d}: call {d} returned {s}\n", .{ now, id, name });
    } else |err| {
        try out.print("tick {d}: call {d} failed with {t}\n", .{ now, id, err });
    }
    return true;
}
