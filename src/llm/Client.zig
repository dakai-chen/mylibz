const Self = @This();

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;
const Uri = std.Uri;
const http = std.http;

const Message = @import("types.zig").Message;
const ChatCompletionsResponse = @import("types.zig").ChatCompletionsResponse;

io: Io,
arena: ArenaAllocator,

http_client: http.Client,
endpoints: Endpoints,
authorization: []const u8,

pub const Options = struct {
    base_url: []const u8,
    api_key: []const u8,
};

pub fn init(io: Io, allocator: Allocator, options: Options) !Self {
    var arena: ArenaAllocator = .init(allocator);
    errdefer arena.deinit();

    const endpoints: Endpoints = try .initLeaky(arena.allocator(), options.base_url);
    const authorization = try arena.allocator().print("Bearer {s}", .{options.api_key});

    return .{
        .io = io,
        .arena = arena,
        .http_client = .{ .io = io, .allocator = allocator },
        .endpoints = endpoints,
        .authorization = authorization,
    };
}

pub fn deinit(self: *Self) void {
    self.http_client.deinit();
    self.arena.deinit();
}

pub fn chatCompletions(self: *Self, allocator: Allocator, model: []const u8, messages: []const Message) !std.json.Parsed(ChatCompletionsResponse) {
    var request = try self.http_client.request(.POST, self.endpoints.chat_completions, .{
        .extra_headers = &.{
            .{ .name = "Authorization", .value = self.authorization },
            .{ .name = "Content-Type", .value = "application/json" },
        },
    });
    defer request.deinit();

    const request_params = try self.rawAllocator().print("{f}", .{std.json.fmt(.{
        .model = model,
        .messages = messages,
        .temperature = 0.7,
        .top_p = 1,
        .max_completion_tokens = 10240,
        .stream = false,
    }, .{})});
    defer self.rawAllocator().free(request_params);
    try request.sendBodyComplete(request_params);

    var redirect_buffer: [4096]u8 = undefined;
    var response = request.receiveHead(&redirect_buffer) catch |err| switch (err) {
        error.ReadFailed => {
            const connection = request.connection orelse return err;
            return connection.getReadError() orelse return err;
        },
        else => return err,
    };
    if (response.head.status != .ok) {
        std.log.debug("{f}: status {s}", .{ self.endpoints.chat_completions, @tagName(response.head.status) });
        return error.ResponseError;
    }

    var transfer_buffer: [4096]u8 = undefined;
    const body_reader = response.reader(&transfer_buffer);
    var json_reader: std.json.Reader = .init(self.rawAllocator(), body_reader);
    defer json_reader.deinit();
    return std.json.parseFromTokenSource(ChatCompletionsResponse, allocator, &json_reader, .{
        .allocate = .alloc_always,
        .ignore_unknown_fields = true,
    });
}

inline fn rawAllocator(self: *const Self) Allocator {
    return self.arena.child_allocator;
}

const Endpoints = struct {
    chat_completions: Uri,

    pub fn initLeaky(allocator: Allocator, base_url: []const u8) !Endpoints {
        return .{
            .chat_completions = try .parse(try join(allocator, base_url, "/v1/chat/completions")),
        };
    }

    fn join(allocator: Allocator, base: []const u8, path: []const u8) ![]const u8 {
        if (base.len == 0) return allocator.dupe(u8, path);
        if (path.len == 0) return allocator.dupe(u8, base);
        const base_trimmed = if (base[base.len - 1] == '/') base[0 .. base.len - 1] else base;
        const path_trimmed = if (path[0] == '/') path[1..] else path;
        return allocator.print("{s}/{s}", .{ base_trimmed, path_trimmed });
    }
};
