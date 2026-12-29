//! What the functions of `handlers.zig` wait for. Each wait takes a few instructions, so a count
//! shows what the generated code costs.
const Row = struct { value: u64 };

const Session = struct {
    db: *Database,

    pub fn find(session: Session, id: u64) Pending(error{Lost}!Row) {
        return session.db.find(id);
    }

    pub fn close(session: Session) Pending(void) {
        return .{ .db = session.db, .value = {} };
    }
};

pub const Database = struct {
    /// How many times each wait says that its answer is not there yet.
    pauses: u32,
    salt: u64,

    pub fn open(db: *Database) Pending(error{Lost}!Session) {
        return .{ .db = db, .value = Session{ .db = db } };
    }

    pub fn find(db: *Database, id: u64) Pending(error{Lost}!Row) {
        return .{ .db = db, .value = Row{ .value = id +% db.salt } };
    }

    pub fn sum(db: *Database, items: []const u64) Sum {
        return .{ .db = db, .items = items };
    }
};

fn Pending(comptime Result: type) type {
    return struct {
        db: *Database,
        value: Result,
        polls: u32 = 0,

        pub const WaitResult = Result;
        pub const waits_for_promise = false;

        pub fn wait_poll(pending: *@This()) ?Result {
            if (pending.polls == pending.db.pauses) return pending.value;
            pending.polls += 1;
            return null;
        }

        pub fn wait_stop(_: *@This()) void {}
    };
}

/// Reads `items` when the answer is there.
const Sum = struct {
    db: *Database,
    items: []const u64,
    polls: u32 = 0,

    pub const WaitResult = error{Lost}!u64;
    pub const waits_for_promise = false;

    pub fn wait_poll(sum: *Sum) ?WaitResult {
        if (sum.polls == sum.db.pauses) {
            var total: u64 = 0;
            for (sum.items) |item| total +%= item;
            return total;
        }
        sum.polls += 1;
        return null;
    }

    pub fn wait_stop(_: *Sum) void {}
};
