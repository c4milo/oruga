//! Handlers that oruga refuses, one for each reason. The file need not compile.
fn result() u32 {
    _ = wait(op) catch 0;
    return 1;
}
fn any(x: anytype) !void {
    try wait(x);
}
fn known(comptime n: u32) !void {
    try wait(op(n));
}
fn two_things() !void {
    try wait(a, b);
}
fn by_pointer() !void {
    if (box) |*x| try wait(x.op());
}
fn inline_case() !void {
    switch (kind) {
        inline else => |x| try wait(x),
    }
}
fn case_pointer() !void {
    switch (kind) {
        .a => |*x| try wait(x.op()),
    }
}
fn loop_else() !void {
    while (more()) try wait(op) else done();
}
fn for_else() !void {
    for (list) |x| try wait(x) else done();
}
fn two_waits() !void {
    use(try wait(a), try wait(b));
}
fn place() !void {
    list[next()] = try wait(op);
}
fn total() !void {
    ctx.total += try wait(op);
}
fn not_first() !void {
    use(next(), try wait(op));
}
fn capture_error() !void {
    errdefer |e| log(e);
    try wait(op);
}
fn labelled() !void {
    done: {
        try wait(op);
        break :done;
    }
}
fn comptime_local() !void {
    comptime var n = 0;
    try wait(op(n));
}
fn after_catch() !void {
    const x = first() catch try wait(op);
    use(x);
}
fn inner_function() !void {
    const S = struct {
        fn f() void {}
    };
    try wait(op(S));
}
fn this() !void {
    const T = @This();
    try wait(op(T));
}
fn leaves_defer() !void {
    while (more()) {
        defer {
            wait(op) catch {};
            break;
        }
    }
}
