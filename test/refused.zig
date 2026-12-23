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
fn loop_else() !void {
    while (more()) try await(op) else done();
}
fn for_else() !void {
    for (list) |x| try await(x) else done();
}
fn two_waits() !void {
    use(try await(a), try await(b));
}
fn place() !void {
    list[next()] = try await(op);
}
fn total() !void {
    ctx.total += try await(op);
}
fn not_first() !void {
    use(next(), try await(op));
}
fn capture_error() !void {
    errdefer |e| log(e);
    try await(op);
}
fn labelled() !void {
    done: {
        try await(op);
        break :done;
    }
}
fn comptime_local() !void {
    comptime var n = 0;
    try await(op(n));
}
fn after_catch() !void {
    const x = first() catch try await(op);
    use(x);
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
