//! Handlers that oruga refuses, one for each reason. The file need not compile.
fn result() u32 {
    _ = await(op) catch 0;
    return 1;
}
fn any(x: anytype) !void {
    try await(x);
}
fn known(comptime n: u32) !void {
    try await(op(n));
}
fn two_things() !void {
    try await(a, b);
}
fn by_pointer() !void {
    if (box) |*x| try await(x.op());
}
fn inline_case() !void {
    switch (kind) {
        inline else => |x| try await(x),
    }
}
fn case_pointer() !void {
    switch (kind) {
        .a => |*x| try await(x.op()),
    }
}
fn comptime_local() !void {
    comptime var n = 0;
    try await(op(n));
}
fn inner_function() !void {
    const S = struct {
        fn f() void {}
    };
    try await(op(S));
}
fn this() !void {
    const T = @This();
    try await(op(T));
}
fn leaves_defer() !void {
    while (more()) {
        defer {
            await(op) catch {};
            break;
        }
    }
}
fn several_names() !void {
    const a, const b = try await(op);
    use(a, b);
}
fn switch_label() !void {
    again: switch (kind) {
        .a => try await(op),
        else => continue :again .a,
    }
}
fn inline_while() !void {
    inline while (more()) try await(op);
}
fn inline_for() !void {
    inline for (list) |x| try await(x);
}
fn assembly() !void {
    use(asm (""
        : [r] "={rax}" (-> u32),
        : [q] "{rbx}" (try await(op)),
    ));
}
fn no_type(id: u32) !void {
    try await(op(@ptrCast(&.{id})));
}
