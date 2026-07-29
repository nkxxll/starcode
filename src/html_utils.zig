const std = @import("std");
const Allocating = std.Io.Writer.Allocating;
const Allocator = std.mem.Allocator;

pub const Attribute = struct {
    name: []const u8,
    value: []const u8,
};

pub const HtmlTag = enum {
    html,
    head,
    meta,
    title,
    link,
    style,
    script,
    body,
    area,
    base,
    embed,
    header,
    footer,
    nav,
    main,
    section,
    article,
    aside,
    div,
    span,
    p,
    br,
    hr,
    a,
    img,
    figure,
    figcaption,
    h1,
    h2,
    h3,
    h4,
    h5,
    h6,
    strong,
    em,
    small,
    blockquote,
    code,
    pre,
    ul,
    ol,
    li,
    dl,
    dt,
    dd,
    form,
    label,
    input,
    button,
    select,
    option,
    textarea,
    table,
    thead,
    tbody,
    tfoot,
    tr,
    th,
    td,
    caption,
    colgroup,
    col,
    video,
    audio,
    source,
    track,
    param,
    wbr,
    canvas,
    iframe,
    svg,
    path,
};

pub const Element = struct {
    tag: HtmlTag,
    attributes: []const Attribute = &.{},
    children: []const Node = &.{},
};

pub const List = struct {
    items: []const Node,
};

pub const Node = union(enum) {
    text: []const u8,
    element: Element,
    list: List,
};

pub const HtmlWriter = struct {
    const Self = @This();

    allocator: Allocator,

    pub fn init(allocator: Allocator) Self {
        return .{ .allocator = allocator };
    }

    /// Renders the tree into an owned, HTML-escaped string.
    /// The caller owns the returned memory and must free it with this writer's allocator.
    pub fn to_html(self: Self, root: Node) ![]u8 {
        var output = Allocating.init(self.allocator);
        errdefer output.deinit();

        try write_node(&output.writer, root);
        return try output.toOwnedSlice();
    }
};

fn write_node(writer: *std.Io.Writer, node: Node) !void {
    switch (node) {
        .text => |text| try write_escaped(writer, text, false),
        .list => |list| {
            for (list.items) |child| try write_node(writer, child);
        },
        .element => |element| {
            const tag = @tagName(element.tag);
            try writer.print("<{s}", .{tag});
            for (element.attributes) |attribute| {
                try writer.print(" {s}=\"", .{attribute.name});
                try write_escaped(writer, attribute.value, true);
                try writer.writeByte('"');
            }

            if (is_void_tag(element.tag)) {
                try writer.writeByte('>');
                return;
            }

            try writer.writeByte('>');
            for (element.children) |child| try write_node(writer, child);
            try writer.print("</{s}>", .{tag});
        },
    }
}

fn is_void_tag(tag: HtmlTag) bool {
    return switch (tag) {
        .area, .base, .br, .col, .embed, .hr, .img, .input, .link, .meta, .param, .source, .track, .wbr => true,
        else => false,
    };
}

fn write_escaped(writer: *std.Io.Writer, text: []const u8, attribute: bool) !void {
    for (text) |character| {
        const replacement: ?[]const u8 = switch (character) {
            '&' => "&amp;",
            '<' => "&lt;",
            '>' => "&gt;",
            '"' => if (attribute) "&quot;" else null,
            '\'' => if (attribute) "&#39;" else null,
            else => null,
        };

        if (replacement) |value| {
            try writer.writeAll(value);
        } else {
            try writer.writeByte(character);
        }
    }
}

test "renders nested html tree and escapes content" {
    const attributes = [_]Attribute{
        .{ .name = "title", .value = "say \"hello\"" },
    };
    const children = [_]Node{
        .{ .text = "<hello> & goodbye" },
        .{ .element = .{
            .tag = .br,
        } },
    };
    const root = Node{ .element = .{
        .tag = .div,
        .attributes = &attributes,
        .children = &children,
    } };

    const html = try HtmlWriter.init(std.testing.allocator).to_html(root);
    defer std.testing.allocator.free(html);

    try std.testing.expectEqualStrings(
        "<div title=\"say &quot;hello&quot;\"><hello> &amp; goodbye<br></div>",
        html,
    );
}

test "renders lists as fragments" {
    const items = [_]Node{
        .{ .element = .{ .tag = .span, .children = &.{.{ .text = "one" }} } },
        .{ .element = .{ .tag = .span, .children = &.{.{ .text = "two" }} } },
    };

    const html = try HtmlWriter.init(std.testing.allocator).to_html(.{ .list = .{ .items = &items } });
    defer std.testing.allocator.free(html);

    try std.testing.expectEqualStrings("<span>one</span><span>two</span>", html);
}
