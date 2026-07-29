const std = @import("std");
const sqlite = @import("sqlite.zig");

pub const Error = sqlite.Error;

pub const CodeSnippet = struct {
    id: i64,
    name: []u8,
    code: []u8,
    allocator: std.mem.Allocator,

    pub fn init(
        allocator: std.mem.Allocator,
        id: i64,
        name: []const u8,
        code: []const u8,
    ) !CodeSnippet {
        const owned_name = try allocator.dupe(u8, name);
        errdefer allocator.free(owned_name);

        return .{
            .id = id,
            .name = owned_name,
            .code = try allocator.dupe(u8, code),
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *CodeSnippet) void {
        self.allocator.free(self.name);
        self.allocator.free(self.code);
        self.* = undefined;
    }
};

pub const CodeSnippetManager = struct {
    allocator: std.mem.Allocator,
    database: sqlite.Database,

    pub fn init(allocator: std.mem.Allocator, database_path: []const u8) Error!CodeSnippetManager {
        var database = try sqlite.Database.open(allocator, database_path);
        errdefer database.close();

        try database.exec(
            "CREATE TABLE IF NOT EXISTS code_snippets (" ++
                "id INTEGER PRIMARY KEY AUTOINCREMENT, " ++
                "name TEXT NOT NULL, " ++
                "code TEXT NOT NULL)",
        );

        return .{ .allocator = allocator, .database = database };
    }

    pub fn deinit(self: *CodeSnippetManager) void {
        self.database.close();
    }

    pub fn add_code_snippet(self: *CodeSnippetManager, name: []const u8, code: []const u8) Error!CodeSnippet {
        var statement = try self.database.prepare(
            "INSERT INTO code_snippets (name, code) VALUES (?, ?)",
        );
        defer statement.deinit();

        try statement.bindText(1, name);
        try statement.bindText(2, code);
        _ = try statement.step();

        return CodeSnippet.init(
            self.allocator,
            self.database.lastInsertRowId(),
            name,
            code,
        ) catch |err| switch (err) {
            error.OutOfMemory => error.OutOfMemory,
        };
    }

    pub fn remove_code_snippet(self: *CodeSnippetManager, id: i64) Error!bool {
        var statement = try self.database.prepare("DELETE FROM code_snippets WHERE id = ?");
        defer statement.deinit();

        try statement.bindInt64(1, id);
        _ = try statement.step();
        return self.database.changes() != 0;
    }

    pub fn get_code_snippet(self: *CodeSnippetManager, id: i64) Error!?CodeSnippet {
        var statement = try self.database.prepare(
            "SELECT id, name, code FROM code_snippets WHERE id = ?",
        );
        defer statement.deinit();

        try statement.bindInt64(1, id);
        if (!(try statement.step())) return null;
        return try self.from_statement(&statement);
    }

    pub fn get_all_code_snippets(self: *CodeSnippetManager) Error![]CodeSnippet {
        var statement = try self.database.prepare(
            "SELECT id, name, code FROM code_snippets ORDER BY id",
        );
        defer statement.deinit();

        return try self.read_snippets(&statement);
    }

    pub fn search_code_snippet(
        self: *CodeSnippetManager,
        name: []const u8,
        code: []const u8,
    ) Error![]CodeSnippet {
        var statement = try self.database.prepare(
            "SELECT id, name, code FROM code_snippets " ++
                "WHERE name LIKE '%' || ? OR code LIKE '%' || ? ORDER BY id",
        );
        defer statement.deinit();

        try statement.bindText(1, name);
        try statement.bindText(2, code);
        return try self.read_snippets(&statement);
    }

    pub fn free_code_snippets(self: *CodeSnippetManager, snippets: []CodeSnippet) void {
        for (snippets) |*snippet| snippet.deinit();
        self.allocator.free(snippets);
    }

    fn from_statement(self: *CodeSnippetManager, statement: *const sqlite.Statement) !CodeSnippet {
        return CodeSnippet.init(
            self.allocator,
            statement.columnInt64(0),
            statement.columnText(1),
            statement.columnText(2),
        );
    }

    fn read_snippets(self: *CodeSnippetManager, statement: *sqlite.Statement) Error![]CodeSnippet {
        var snippets = std.ArrayList(CodeSnippet).init(self.allocator);
        errdefer {
            for (snippets.items) |*snippet| snippet.deinit();
            snippets.deinit();
        }

        while (try statement.step()) {
            var snippet = try self.from_statement(statement);
            errdefer snippet.deinit();
            try snippets.append(snippet);
        }

        return try snippets.toOwnedSlice();
    }
};

test "code snippet manager stores, searches, and removes snippets" {
    var manager = try CodeSnippetManager.init(std.testing.allocator, ":memory:");
    defer manager.deinit();

    var added = try manager.add_code_snippet("zig hello", "std.debug.print(\"hello\", .{});");
    defer added.deinit();
    try std.testing.expectEqualStrings("zig hello", added.name);

    var found = (try manager.get_code_snippet(added.id)).?;
    defer found.deinit();
    try std.testing.expectEqualStrings(added.code, found.code);

    const search_results = try manager.search_code_snippet("hello", "");
    defer manager.free_code_snippets(search_results);
    try std.testing.expectEqual(@as(usize, 1), search_results.len);

    const all_results = try manager.get_all_code_snippets();
    defer manager.free_code_snippets(all_results);
    try std.testing.expectEqual(@as(usize, 1), all_results.len);

    try std.testing.expect(try manager.remove_code_snippet(added.id));
    try std.testing.expect((try manager.get_code_snippet(added.id)) == null);
}
