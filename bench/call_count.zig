//! The program that `zig build instructions` counts: one function of `handlers.zig`, called a
//! given number of times.
//!
//!     call_count <function> <pauses> <rounds>
//!
//! Each wait of the function pauses `pauses` times before its answer is there.
const std = @import("std");
const handlers = @import("handlers");
const Database = @import("database").Database;

const Function = enum { calls, while_loop, for_loop, choice, expression };

/// Not inlined, as in a program whose loop holds many calls.
noinline fn poll(call: anytype) ?anyerror!u64 {
    return call.wait_poll();
}

fn run(comptime function: anytype, db: *Database, rounds: u64) !u64 {
    var total: u64 = 0;
    for (0..rounds) |round| {
        var call = function(db, round);
        std.mem.doNotOptimizeAway(&call);
        // Bounded: each wait of the call pauses `pauses` times.
        const result = while (true) {
            if (poll(&call)) |result| break result;
        };
        total +%= try result;
    }
    return total;
}

pub fn main(init: std.process.Init) !void {
    const arguments = try init.minimal.args.toSlice(init.arena.allocator());
    if (arguments.len != 4) return error.WrongArguments;
    const function = std.meta.stringToEnum(Function, arguments[1]) orelse return error.UnknownFunction;
    var db: Database = .{ .pauses = try std.fmt.parseInt(u32, arguments[2], 10), .salt = 7 };
    const rounds = try std.fmt.parseInt(u64, arguments[3], 10);
    const total = switch (function) {
        .calls => try run(handlers.calls, &db, rounds),
        .while_loop => try run(handlers.while_loop, &db, rounds),
        .for_loop => try run(handlers.for_loop, &db, rounds),
        .choice => try run(handlers.choice, &db, rounds),
        .expression => try run(handlers.expression, &db, rounds),
    };
    std.mem.doNotOptimizeAway(total);
}
