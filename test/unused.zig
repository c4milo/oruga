//! Zig refuses this local without a look at a type, so oruga prints the error of this file.
const await = @import("oruga").await;

fn unused(op: anyerror) !void {
    const answer = try await(op);
}
