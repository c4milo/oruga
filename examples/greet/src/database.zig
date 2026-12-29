//! A database that answers each request one tick after it. It stands for a driver on an event loop.
const std = @import("std");

pub const Row = struct { name: []const u8 };

pub const Database = struct {
    now: u32 = 0,

    pub fn open(db: *Database) Request(anyerror!Session) {
        return .{ .db = db, .answer = Session{ .db = db } };
    }
};

pub const Session = struct {
    db: *Database,

    pub fn find(session: Session, id: u32) Request(anyerror!Row) {
        const names = [_][]const u8{ "Ada", "Grace" };
        return .{ .db = session.db, .answer = if (id < names.len) .{ .name = names[id] } else error.NotFound };
    }

    pub fn close(session: Session) Request(void) {
        return .{ .db = session.db, .answer = {} };
    }
};

/// A thing to wait for. These four public declarations are all that it needs.
fn Request(comptime Answer: type) type {
    return struct {
        db: *Database,
        answer: Answer,
        ready_at: ?u32 = null,

        pub const WaitResult = Answer;
        pub const waits_for_promise = false;

        /// Null until the answer is there. The first call sends the request.
        pub fn wait_poll(request: *@This()) ?WaitResult {
            const ready_at = request.ready_at orelse {
                request.ready_at = request.db.now + 1;
                return null;
            };
            return if (request.db.now >= ready_at) request.answer else null;
        }

        /// Asks the request to end early. This one ends at its next tick in any case.
        pub fn wait_stop(_: *@This()) void {}
    };
}
