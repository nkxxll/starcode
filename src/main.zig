const starcode = @import("starcode");
const datastar = @import("datastar.zig");
const std = @import("std");
const Io = std.Io;
const log = std.log;
const html = starcode.html_utils;
const Allocator = std.mem.Allocator;
const Template = @import("templating.zig").Template;

const PORT = 8080;
const MESSAGE = "Hello, world!";

pub const std_options = std.Options{ .log_level = .info };

const AppContext = struct {
    // Put application-wide dependencies and configuration here. This value is
    // shared by all connections, so mutable fields need synchronization.
    io: Io,
    long_lived_allocator: std.mem.Allocator,
    message: []const u8,
};

pub fn main(init: std.process.Init) !void {
    const app_context = AppContext{
        .io = init.io,
        .long_lived_allocator = init.gpa,
        .message = MESSAGE,
    };

    const address = try Io.net.IpAddress.parseIp6("::", PORT);
    var listener = try address.listen(app_context.io, .{ .reuse_address = true });
    defer listener.deinit(app_context.io);

    var group: Io.Group = .init;
    defer group.cancel(app_context.io);

    log.info("Datastar Hello World → http://localhost:{}/", .{PORT});

    while (true) {
        const conn = try listener.accept(app_context.io);
        group.concurrent(app_context.io, handleConnection, .{ &app_context, conn }) catch |err| {
            log.err("spawn handler error: {}", .{err});
            conn.close(app_context.io);
            continue;
        };
    }
}

fn handleConnection(app_context: *const AppContext, conn: Io.net.Stream) Io.Cancelable!void {
    const io = app_context.io;

    defer conn.close(io);

    var read_buffer: [4096]u8 = undefined;
    var write_buffer: [4096]u8 = undefined;
    var reader = conn.reader(io, &read_buffer);
    var writer = conn.writer(io, &write_buffer);

    // This allocator is connection-local and must not be shared between
    // concurrent handlers. It is reset after each request below.
    var temporary_arena: std.heap.ArenaAllocator = .init(app_context.long_lived_allocator);
    defer temporary_arena.deinit();

    while (true) {
        defer _ = temporary_arena.reset(.retain_capacity);

        var server = std.http.Server.init(&reader.interface, &writer.interface);
        var request = server.receiveHead() catch break;

        handleRequest(temporary_arena.allocator(), app_context, &request) catch |err| {
            log.err("handler error: {}", .{err});
            _ = request.respond("internal error", .{ .status = .internal_server_error }) catch {};
            break;
        };
    }
}

fn handleRequest(
    arena: std.mem.Allocator,
    app_context: *const AppContext,
    request: *std.http.Server.Request,
) !void {
    const target = request.head.target;
    const path = if (std.mem.indexOfScalar(u8, target, '?')) |i| target[0..i] else target;

    if (std.mem.eql(u8, path, "/")) return serveIndex(arena, request);
    if (std.mem.eql(u8, path, "/add")) {
        if (request.head.method == .POST) return handleAdd(arena, request);
        return serveAdd(request);
    }
    if (std.mem.eql(u8, path, "/hello")) return serveHello(request);
    if (std.mem.eql(u8, path, "/search")) return handleSearch(arena, request);
    if (std.mem.eql(u8, path, "/hello-world")) return streamHello(arena, app_context, request);
    try request.respond("not found", .{ .status = .not_found });
}

fn handleSearch(arena: std.mem.Allocator, request: *std.http.Server.Request) !void {
    const Signals = struct { search: []const u8 = "" };
    const signals = try datastar.readSignals(Signals, arena, request);

    const children = [_]html.Node{
        .{ .element = .{
            .tag = .strong,
            .children = &.{.{ .text = "Search received." }},
        } },
        .{ .text = "Search value: " },
        .{ .element = .{
            .tag = .span,
            .children = &.{.{ .text = signals.search }},
        } },
    };
    const body = try html.HtmlWriter.init(arena).to_html(.{ .element = .{
        .tag = .div,
        .attributes = &.{
            .{ .name = "id", .value = "search-results" },
            .{ .name = "class", .value = "empty" },
        },
        .children = &children,
    } });

    try request.respond(body, .{
        .extra_headers = &.{
            .{ .name = "content-type", .value = "text/html; charset=UTF-8" },
            .{ .name = "datastar-selector", .value = "#search-results" },
        },
    });
}

fn handleAdd(arena: std.mem.Allocator, request: *std.http.Server.Request) !void {
    const Signals = struct {
        title: []const u8 = "",
        code: []const u8 = "",
    };
    const signals = try datastar.readSignals(Signals, arena, request);
    const message = if (signals.title.len == 0 or signals.code.len == 0)
        "Add a title and some code before saving."
    else
        "Snippet captured. It is ready to be added to your collection.";

    const status_class = if (signals.title.len == 0 or signals.code.len == 0) "status error" else "status success";
    const children = [_]html.Node{.{ .text = message }};
    const status = try html.HtmlWriter.init(arena).to_html(.{ .element = .{
        .tag = .div,
        .attributes = &.{
            .{ .name = "id", .value = "form-status" },
            .{ .name = "class", .value = status_class },
            .{ .name = "role", .value = "status" },
        },
        .children = &children,
    } });

    try request.respond(status, .{
        .extra_headers = &.{
            .{ .name = "content-type", .value = "text/html; charset=UTF-8" },
            .{ .name = "datastar-selector", .value = "#form-status" },
        },
    });
}

fn serveIndex(allocator: Allocator, request: *std.http.Server.Request) !void {
    const template = Template.init("html/index.html");
    const index = try template.render(allocator, .{ .search = "<div>here should be a search list</div>" });
    defer allocator.free(index);
    try request.respond(index, .{
        .extra_headers = &.{
            .{ .name = "content-type", .value = "text/html; charset=UTF-8" },
        },
    });
}

fn serveAdd(request: *std.http.Server.Request) !void {
    try request.respond(@embedFile("html/add.html"), .{
        .extra_headers = &.{
            .{ .name = "content-type", .value = "text/html; charset=UTF-8" },
        },
    });
}

fn serveHello(request: *std.http.Server.Request) !void {
    try request.respond(@embedFile("html/hello.html"), .{
        .extra_headers = &.{
            .{ .name = "content-type", .value = "text/html; charset=UTF-8" },
        },
    });
}

// streamHello using ultra-low-level vanilla stdlib code to do the streaming
// In a real development, you will more than likely want to use a proper web framework on top of vanilla stdlib
// ... but here is exactly all the low level steps you need to do SSE streaming correctly
fn streamHello(
    arena: std.mem.Allocator,
    app_context: *const AppContext,
    request: *std.http.Server.Request,
) !void {
    const Signals = struct { delay_ms: i64 };
    const signals = datastar.readSignals(Signals, arena, request) catch Signals{ .delay_ms = 0 };
    log.info("Print Hello World with {}ms delay", .{signals.delay_ms});

    var body_buffer: [4096]u8 = undefined;
    var body = try request.respondStreaming(&body_buffer, .{
        .respond_options = .{
            .extra_headers = &.{
                .{ .name = "content-type", .value = "text/event-stream; charset=UTF-8" },
                .{ .name = "cache-control", .value = "no-cache" },
            },
        },
    });
    try body.flush(); // push headers to the wire before first SSE event

    for (0..app_context.message.len) |i| {
        const msg = app_context.message[0 .. i + 1];
        const message_element = try html.HtmlWriter.init(arena).to_html(.{ .element = .{
            .tag = .div,
            .attributes = &.{.{ .name = "id", .value = "message" }},
            .children = &.{.{ .text = msg }},
        } });
        const block = try datastar.patchElements(arena, message_element, .{});
        std.debug.print("\r{s}\x1b[K", .{msg});
        try body.writer.writeAll(block);
        try body.writer.flush(); // drain body buffer → http_protocol_output
        try body.flush(); // flush http_protocol_output → wire
        if (signals.delay_ms > 0) {
            app_context.io.sleep(.fromMilliseconds(signals.delay_ms), .real) catch {};
        }
    }
    std.debug.print("\n", .{});
    try body.end();
}
