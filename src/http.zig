const builtin = @import("builtin");

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;
const Io = std.Io;
const IpAddress = Io.net.IpAddress;
const Stream = Io.net.Stream;
const Server = std.http.Server;
const Method = std.http.Method;
const Request = std.http.Server.Request;

pub fn run(io: Io, allocator: Allocator, address: IpAddress, state: ?*anyopaque, service: Service) !void {
    var tcp_listener = try address.listen(io, .{});
    defer tcp_listener.deinit(io);

    std.log.info("listening on {f}", .{address});

    var group: Io.Group = .init;
    defer group.cancel(io);

    // 获取并处理客户端连接
    while (true) {
        const stream = try tcp_listener.accept(io);
        group.concurrent(io, handleConnection, .{ io, allocator, stream, state, service }) catch {
            stream.close(io);
        };
    }
}

fn handleConnection(io: Io, allocator: Allocator, stream: Stream, state: ?*anyopaque, service: Service) void {
    handleConnectionImpl(io, allocator, stream, state, service) catch |err| {
        std.log.err("handle connection error: {s}", .{@errorName(err)});
    };
}

fn handleConnectionImpl(io: Io, allocator: Allocator, stream: Stream, state: ?*anyopaque, service: Service) !void {
    const peer_address = stream.socket.address;
    defer {
        stream.close(io);
        std.log.info("[{f}] connection closed", .{peer_address});
    }
    std.log.info("[{f}] new connection", .{peer_address});

    var reader_buffer: [4096]u8 = undefined;
    var reader = stream.reader(io, &reader_buffer);

    var writer_buffer: [4096]u8 = undefined;
    var writer = stream.writer(io, &writer_buffer);

    var server: Server = .init(&reader.interface, &writer.interface);
    while (true) {
        var request = server.receiveHead() catch |err| switch (err) {
            error.HttpConnectionClosing => break,
            else => return err,
        };
        const path_and_query = splitOnce(u8, request.head.target, '?') orelse .{ request.head.target, "" };

        std.log.info("[{f}] {s} {s}", .{ peer_address, @tagName(request.head.method), request.head.target });

        var ctx: RequestContext = .{
            .io = io,
            .arena = .init(allocator),
            .request = &request,
            .state = state,
            .path = path_and_query[0],
            .query = path_and_query[1],
        };
        defer ctx.arena.deinit();

        try service.call(&ctx);
        if (!ctx.is_responded) break;
        if (!ctx.request.head.keep_alive) break;
    }
}

fn splitOnce(comptime T: type, buffer: []const T, delimiter: T) ?struct { []const T, []const T } {
    if (std.mem.findScalar(T, buffer, delimiter)) |i| {
        return .{ buffer[0..i], buffer[i + 1 ..] };
    } else {
        return null;
    }
}

pub const RequestContext = struct {
    io: Io,
    arena: ArenaAllocator,
    request: *Request,
    state: ?*anyopaque,
    path: []const u8,
    query: []const u8,
    is_responded: bool = false,

    pub const BodyJsonOptions = struct {
        temp_allocator: ?Allocator = null,
        ignore_unknown_fields: bool = true,
    };

    pub fn stateAs(self: *const RequestContext, comptime T: type) *T {
        return @ptrCast(@alignCast(self.state orelse @panic("http: state not set")));
    }

    pub fn body(self: *RequestContext, allocator: Allocator, limit: Io.Limit) ![]u8 {
        var buffer: [4096]u8 = undefined;
        var reader = try self.request.readerExpectContinue(&buffer);
        return reader.allocRemaining(allocator, limit);
    }

    pub fn bodyJson(self: *RequestContext, comptime T: type, allocator: Allocator, limit: Io.Limit, options: BodyJsonOptions) !std.json.Parsed(T) {
        const buffer_allocator = options.temp_allocator orelse self.arena.allocator();
        const bytes = try self.body(buffer_allocator, limit);
        defer buffer_allocator.free(bytes);
        return std.json.parseFromSlice(T, allocator, bytes, .{
            .allocate = .alloc_always,
            .ignore_unknown_fields = options.ignore_unknown_fields,
        });
    }

    pub fn respond(self: *RequestContext, content: []const u8, options: Request.RespondOptions) !void {
        try self.markResponded();
        return self.request.respond(content, options);
    }

    pub fn respondFile(self: *RequestContext, file: Io.File, options: Request.RespondOptions) !void {
        const st = try file.stat(self.io);
        var reader_buffer: [4096]u8 = undefined;
        var reader = file.reader(self.io, &reader_buffer);
        var writer_buffer: [4096]u8 = undefined;
        var writer = try self.request.respondStreaming(&writer_buffer, .{
            .content_length = st.size,
            .respond_options = options,
        });

        try self.markResponded();
        while (true) {
            _ = reader.interface.stream(&writer.writer, .unlimited) catch |err| switch (err) {
                error.EndOfStream => break,
                else => return err,
            };
        }
        try writer.end();
    }

    fn markResponded(self: *RequestContext) !void {
        if (self.is_responded) {
            if (builtin.optimize == .debug) {
                // 开发期快速暴露重复响应的问题
                @panic("duplicate response");
            }
            return error.DuplicateResponse;
        }
        self.is_responded = true;
    }
};

pub const Service = struct {
    userdata: ?*anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        call: *const fn (userdata: ?*anyopaque, ctx: *RequestContext) anyerror!void,
    };

    pub fn call(self: Service, ctx: *RequestContext) anyerror!void {
        return self.vtable.call(self.userdata, ctx);
    }

    pub fn fromFn(f: *const fn (ctx: *RequestContext) anyerror!void) Service {
        return .{
            .userdata = @constCast(f),
            .vtable = &.{ .call = struct {
                fn invoke(userdata: ?*anyopaque, ctx: *RequestContext) anyerror!void {
                    const handler: *const fn (ctx: *RequestContext) anyerror!void = @ptrCast(@alignCast(userdata));
                    return handler(ctx);
                }
            }.invoke },
        };
    }
};

pub const Route = struct {
    method: Method,
    path: []const u8,
    service: Service,
};

pub const Router = struct {
    routes: []const Route,

    pub fn service(self: *Router) Service {
        return .{
            .userdata = self,
            .vtable = &.{ .call = call },
        };
    }

    fn call(userdata: ?*anyopaque, ctx: *RequestContext) !void {
        const self: *Router = @ptrCast(@alignCast(userdata));
        for (self.routes) |route| {
            if (route.method == ctx.request.head.method and std.mem.eql(u8, route.path, ctx.path)) {
                return route.service.call(ctx) catch |err| {
                    if (ctx.is_responded) return err;
                    return ctx.respond(@errorName(err), .{ .status = .internal_server_error });
                };
            }
        }
        return ctx.respond("not found", .{ .status = .not_found });
    }
};
