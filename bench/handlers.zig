//! The functions that `zig build instructions` counts. The generator reads this file.
const await = @import("oruga").await;
const Database = @import("database").Database;

const rows = 8;

/// Three waits, one after another.
pub fn calls(db: *Database, id: u64) !u64 {
    const session = try await(db.open());
    defer await(session.close());
    const row = try await(session.find(id));
    return row.value;
}

pub fn while_loop(db: *Database, id: u64) !u64 {
    var total: u64 = 0;
    var i: u64 = 0;
    while (i < rows) : (i += 1) {
        const row = try await(db.find(id +% i));
        total +%= row.value;
    }
    return total;
}

pub fn for_loop(db: *Database, id: u64) !u64 {
    var total: u64 = 0;
    for (0..rows) |i| {
        const row = try await(db.find(id +% i));
        total +%= row.value;
    }
    return total;
}

/// A cleanup for errors, and a `switch` whose first case waits.
pub fn choice(db: *Database, id: u64) !u64 {
    const session = try await(db.open());
    errdefer await(session.close());
    const row = try await(session.find(id));
    switch (row.value % 2) {
        0 => {
            const next = try await(session.find(id +% 1));
            return next.value;
        },
        else => return row.value,
    }
}

/// Two waits in one statement, and a list with no name that lasts across a wait.
pub fn expression(db: *Database, id: u64) !u64 {
    return id +% (try await(db.find(id))).value *% try await(db.sum(&.{ id, id +% 1 }));
}
