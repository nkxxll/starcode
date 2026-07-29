const std = @import("std");

const c = @cImport({
    @cInclude("sqlite3.h");
});

pub const Error = error{ SqliteError, OutOfMemory };

pub const Database = struct {
    handle: *c.sqlite3,
    allocator: std.mem.Allocator,

    pub fn open(allocator: std.mem.Allocator, path: []const u8) Error!Database {
        const zpath = allocator.dupeZ(u8, path) catch return error.OutOfMemory;
        defer allocator.free(zpath);

        var handle: ?*c.sqlite3 = null;
        const result = c.sqlite3_open(zpath, &handle);
        if (result != c.SQLITE_OK) {
            if (handle) |database| _ = c.sqlite3_close(database);
            return error.SqliteError;
        }

        return .{
            .handle = handle orelse return error.SqliteError,
            .allocator = allocator,
        };
    }

    pub fn close(self: *Database) void {
        _ = c.sqlite3_close(self.handle);
    }

    pub fn changes(self: *const Database) c_int {
        return c.sqlite3_changes(self.handle);
    }

    pub fn lastInsertRowId(self: *const Database) i64 {
        return c.sqlite3_last_insert_rowid(self.handle);
    }

    pub fn lastError(self: *const Database) []const u8 {
        return std.mem.span(c.sqlite3_errmsg(self.handle));
    }

    pub fn exec(self: *Database, sql: []const u8) Error!void {
        const zsql = self.allocator.dupeZ(u8, sql) catch return error.OutOfMemory;
        defer self.allocator.free(zsql);

        const result = c.sqlite3_exec(self.handle, zsql, null, null, null);
        if (result != c.SQLITE_OK) return error.SqliteError;
    }

    pub fn prepare(self: *Database, sql: []const u8) Error!Statement {
        const zsql = self.allocator.dupeZ(u8, sql) catch return error.OutOfMemory;
        defer self.allocator.free(zsql);

        var handle: ?*c.sqlite3_stmt = null;
        const result = c.sqlite3_prepare_v2(self.handle, zsql, -1, &handle, null);
        if (result != c.SQLITE_OK) return error.SqliteError;

        return .{
            .handle = handle orelse return error.SqliteError,
            .database = self,
        };
    }
};

pub const Statement = struct {
    handle: *c.sqlite3_stmt,
    database: *Database,

    pub fn deinit(self: *Statement) void {
        _ = c.sqlite3_finalize(self.handle);
    }

    pub fn bindInt(self: *Statement, index: c_int, value: c_int) Error!void {
        if (c.sqlite3_bind_int(self.handle, index, value) != c.SQLITE_OK) {
            return error.SqliteError;
        }
    }

    pub fn bindInt64(self: *Statement, index: c_int, value: i64) Error!void {
        if (c.sqlite3_bind_int64(self.handle, index, value) != c.SQLITE_OK) {
            return error.SqliteError;
        }
    }

    // The input must remain alive until the statement is finalized.
    pub fn bindText(self: *Statement, index: c_int, value: []const u8) Error!void {
        if (c.sqlite3_bind_text(self.handle, index, value.ptr, @intCast(value.len), null) != c.SQLITE_OK) {
            return error.SqliteError;
        }
    }

    pub fn step(self: *Statement) Error!bool {
        return switch (c.sqlite3_step(self.handle)) {
            c.SQLITE_ROW => true,
            c.SQLITE_DONE => false,
            else => error.SqliteError,
        };
    }

    pub fn columnInt(self: *const Statement, index: c_int) c_int {
        return c.sqlite3_column_int(self.handle, index);
    }

    pub fn columnInt64(self: *const Statement, index: c_int) i64 {
        return c.sqlite3_column_int64(self.handle, index);
    }

    // The returned bytes are owned by SQLite and are valid until the next
    // statement operation or deinit(). Copy them for long-lived storage.
    pub fn columnText(self: *const Statement, index: c_int) []const u8 {
        const text = c.sqlite3_column_text(self.handle, index) orelse return "";
        const length: usize = @intCast(c.sqlite3_column_bytes(self.handle, index));
        return text[0..length];
    }
};

test "sqlite can execute and query" {
    var database = try Database.open(std.testing.allocator, ":memory:");
    defer database.close();

    try database.exec("CREATE TABLE snippets (id INTEGER, body TEXT)");

    var insert = try database.prepare("INSERT INTO snippets VALUES (?, ?)");
    defer insert.deinit();
    try insert.bindInt(1, 1);
    try insert.bindText(2, "const answer = 42;");
    try std.testing.expect(!(try insert.step()));

    var select = try database.prepare("SELECT id, body FROM snippets");
    defer select.deinit();
    try std.testing.expect(try select.step());
    try std.testing.expectEqual(@as(c_int, 1), select.columnInt(0));
    try std.testing.expectEqualStrings("const answer = 42;", select.columnText(1));
    try std.testing.expect(!(try select.step()));
}
