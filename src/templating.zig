const std = @import("std");
const Allocating = std.Io.Writer.Allocating;
const Allocator = std.mem.Allocator;
const log = std.log;

pub const Template = struct {
    template: []const u8,

    const Self = @This();
    pub fn init(comptime path: []const u8) Self {
        const t = @embedFile(path);
        return Self{ .template = t };
    }
    /// Renders fields from `values` into `{{field}}` placeholders.
    /// Whitespace inside a placeholder is ignored, so `{{ field }}` works too.
    /// The caller owns the returned memory and must free it with `allocator`.
    pub fn render(self: Self, allocator: Allocator, values: anytype) ![]u8 {
        const Values = @TypeOf(values);
        if (@typeInfo(Values) != .@"struct") {
            @compileError("Template.render expects an anonymous or named struct");
        }

        var output = Allocating.init(allocator);
        errdefer output.deinit();

        var cursor: usize = 0;
        while (std.mem.indexOfPos(u8, self.template, cursor, "{{")) |start| {
            try output.writer.writeAll(self.template[cursor..start]);

            const content_start = start + 2;
            const end = std.mem.indexOfPos(u8, self.template, content_start, "}}") orelse {
                try output.writer.writeAll(self.template[start..]);
                cursor = self.template.len;
                break;
            };

            const name = std.mem.trim(u8, self.template[content_start..end], " \t\r\n");
            var replaced = false;
            inline for (@typeInfo(Values).@"struct".fields) |field| {
                if (std.mem.eql(u8, name, field.name)) {
                    try writeValue(&output.writer, @field(values, field.name));
                    replaced = true;
                }
            }

            if (!replaced) {
                log.warn("There was a placeholder but no matching variable in the render struct. Placeholder: {s}\n", .{name});
                try output.writer.writeAll(self.template[start .. end + 2]);
            }
            cursor = end + 2;
        }

        try output.writer.writeAll(self.template[cursor..]);
        return try output.toOwnedSlice();
    }
};

fn writeValue(writer: *std.Io.Writer, value: anytype) !void {
    const Value = @TypeOf(value);
    switch (@typeInfo(Value)) {
        .pointer => |pointer| {
            if (pointer.size == .slice and pointer.child == u8) {
                try writer.print("{s}", .{value});
            } else if (pointer.size == .one) {
                switch (@typeInfo(pointer.child)) {
                    .array => |array| {
                        if (array.child == u8) {
                            try writer.print("{s}", .{value});
                        } else {
                            try writer.print("{any}", .{value});
                        }
                    },
                    else => try writer.print("{any}", .{value}),
                }
            } else {
                try writer.print("{any}", .{value});
            }
        },
        else => try writer.print("{any}", .{value}),
    }
}

test "renders fields from an anonymous struct" {
    const template = Template{ .template = "Hello {{name}}, {{count}} items." };
    const values = .{ .name = "Ada", .count = 3 };
    const rendered = try template.render(std.testing.allocator, values);
    defer std.testing.allocator.free(rendered);

    try std.testing.expectEqualStrings("Hello Ada, 3 items.", rendered);
}

test "allows whitespace and preserves unknown placeholders" {
    const template = Template{ .template = "{{ title }} {{missing}}" };
    const rendered = try template.render(std.testing.allocator, .{ .title = "Test" });
    defer std.testing.allocator.free(rendered);

    try std.testing.expectEqualStrings("Test {{missing}}", rendered);
}
