//! Uses promises in a way that `all` must refuse when it runs. The argument names the mistake.
const std = @import("std");
const oruga = @import("oruga");

const One = struct {
    pub const WaitResult = error{Stopped}!u32;
    pub const waits_for_promise = false;
    pub fn wait_poll(_: *One) ?WaitResult {
        return 1;
    }
    pub fn wait_stop(_: *One) void {}
};

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var calls: [2]One = @splat(.{});
    var promises: [2]oruga.Promise(error{Stopped}!u32) = @splat(.{});
    if (std.mem.eql(u8, args[1], "count")) {
        _ = oruga.all(&calls, promises[0..1]);
    } else for (0..2) |_| {
        var pending = oruga.all(&calls, &promises);
        try pending.wait_poll().?;
    }
}
