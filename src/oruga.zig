//! What generated handlers read, and the names that a handler source uses.
//!
//! A thing to wait for is a struct with these declarations:
//!   WaitResult                     the type that the wait gives
//!   wait_poll(*Self) ?WaitResult   null while it is not ready
//!   wait_stop(*Self) void          asks it to end early; polls go on until it gives a result
//! A generated handler is such a struct too, so one handler can wait for another.
pub fn await(pending: anytype) @TypeOf(pending).WaitResult {
    @compileError("run the generator over this file: await() has no body of its own");
}

/// A value of type T for `@TypeOf` alone. Nothing calls it.
pub fn value(comptime T: type) T {
    unreachable;
}

/// A way out of the handler, for `@TypeOf` alone. Nothing calls it.
pub fn never(used: anytype) noreturn {
    _ = used;
    unreachable;
}

/// The type of a local that lives in a frame.
pub fn Kept(comptime T: type, comptime name: []const u8) type {
    if (@typeInfo(T) == .comptime_int or @typeInfo(T) == .comptime_float)
        @compileError("give '" ++ name ++ "' a type: it lives in a frame, so it needs a size");
    return T;
}

/// The end of a body without a return. The compiler reaches this only if the handler can.
pub inline fn end_of_body(comptime T: type, result: *T) void {
    if (@typeInfo(T).error_union.payload != void) @compileError("a function that waits can end without a return");
    result.* = {};
}
