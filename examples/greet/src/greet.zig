//! What you write. The build gives this file to oruga, and the program imports what oruga writes.
const Database = @import("database").Database;
const await = @import("oruga").await;

pub fn greet(db: *Database, id: u32) ![]const u8 {
    const session = try await(db.open());
    defer await(session.close());
    const row = try await(session.find(id));
    return row.name;
}
