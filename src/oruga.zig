//! What generated handlers read, and the names that a handler source uses.
//!
//! A thing to wait for is a struct or a union with these declarations:
//!   WaitResult                     the type that the wait gives
//!   wait_poll(*Self) ?WaitResult   null while it is not ready
//!   wait_stop(*Self) void          asks it to end early; polls go on until it gives a result
//!   waits_for_promise: bool        whether it waits for a promise, itself or in a call that it runs
//! A wait in a `defer` or an `errdefer` needs `waits_for_promise`, and so do the calls of an `all`. When it is
//! true, the type needs one more:
//!   wait_blocked(*const Self, *const Group) bool   see `is_blocked`
//! A generated handler is such a struct too, so one handler can wait for another. A handler can
//! also wait for a `Promise`: it gives `await` a pointer to the promise.
const std = @import("std");
const promise = @import("promise.zig");

pub const Promise = promise.Promise;
pub const Call = promise.Call;
pub const all = promise.all;
pub const Group = promise.Group;
pub const is_blocked = promise.is_blocked;
pub const has_promise_wait = promise.has_promise_wait;
pub const is_promise_address = promise.is_promise_address;

/// Waits for `pending`, and gives its result.
pub fn await(pending: anytype) WaitResult(@TypeOf(pending)) {
    @compileError("run the generator over this file: await() has no body of its own");
}

/// What a wait for a T gives. A T can be a pointer to a promise. This reads the type that `wait_poll` gives.
/// It does not read `@typeInfo(T)`, because the fields of T can depend on the function that waits for it.
pub fn WaitResult(comptime T: type) type {
    return @typeInfo(@TypeOf(value(*T).*.wait_poll())).optional.child;
}

/// The type T of what a loop with `|*item|` reads. Refuses an array, as Zig does: the frame would hold a
/// copy, and each pointer would point into it.
pub fn ItemsByPointer(comptime T: type) type {
    if (@typeInfo(T) == .array) @compileError("a loop with |*item| needs a slice or the address of an array: write for (&items) |*item|");
    return T;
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

/// Whether a value of type T cannot live in a frame, and is the same each time it is read.
pub fn is_static(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .type, .comptime_int, .comptime_float, .enum_literal, .null, .undefined, .@"fn" => true,
        else => false,
    };
}

/// The object of a method: what `kept` points to when it holds a pointer, and `kept` itself if not.
pub inline fn object(kept: anytype) if (is_pointer(@TypeOf(kept.*))) @TypeOf(kept.*) else @TypeOf(kept) {
    return if (comptime is_pointer(@TypeOf(kept.*))) kept.* else kept;
}

fn is_pointer(comptime T: type) bool {
    return @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one;
}

/// The type of the right side of `a += b`.
pub fn Operand(comptime T: type) type {
    return if (@typeInfo(T) == .pointer) usize else T;
}

/// Stands for the type of a parameter that takes any type.
pub const Any = opaque {};

/// The type of parameter `index` of a function.
pub fn Param(comptime F: type, comptime index: usize) type {
    const f = if (@typeInfo(F) == .pointer) @typeInfo(F).pointer.child else F;
    return @typeInfo(f).@"fn".params[index].type orelse Any;
}

/// The type of argument `index` of a method of T, or of a function that a field of T points to.
pub fn MethodParam(comptime T: type, comptime name: []const u8, comptime index: usize) type {
    const Object = if (is_pointer(T)) @typeInfo(T).pointer.child else T;
    if (@typeInfo(Object) == .@"struct" and @hasField(Object, name)) return Param(@FieldType(Object, name), index);
    return Param(@TypeOf(@field(Object, name)), index + 1);
}

/// What a value of type T holds, without the error or the null that can stand for it.
fn Payload(comptime T: type) type {
    return switch (@typeInfo(T)) {
        .error_union => |info| Payload(info.payload),
        .optional => |info| Payload(info.child),
        else => T,
    };
}

/// The type of a field of T. It is `Any` when T is.
pub fn Field(comptime T: type, comptime name: []const u8) type {
    return if (Payload(T) == Any) Any else @FieldType(Payload(T), name);
}

/// The type of an item of T.
pub fn Item(comptime T: type) type {
    return if (Payload(T) == Any) Any else std.meta.Elem(Payload(T));
}

/// What a pointer of type T points to, for a value with `count` items. `Made` is the type that
/// the value has alone, which is the right one where any type can go.
pub fn Pointed(comptime T: type, comptime count: usize, comptime Made: type) type {
    const Pointer = Payload(T);
    if (Pointer == Any) return Made;
    const info = @typeInfo(Pointer).pointer;
    if (info.size == .one) return info.child;
    return if (info.sentinel()) |end| [count:end]info.child else [count]info.child;
}

/// The end of a body without a return. The compiler reaches this only if the handler can.
pub inline fn end_of_body(comptime T: type, result: *T) void {
    if (@typeInfo(T).error_union.payload != void) @compileError("a function that waits can end without a return");
    result.* = {};
}
