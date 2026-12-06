const Self = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;
const Io = std.Io;

const Message = @import("types.zig").Message;

arena: ArenaAllocator,
messages: std.ArrayList(Message),

pub fn init(allocator: Allocator) Self {
    return .{ .arena = .init(allocator), .messages = .empty };
}

pub fn initFromFile(io: Io, allocator: Allocator, path: []const u8) !Self {
    const f = try Io.Dir.cwd().openFile(io, path, .{});
    defer f.close(io);

    var arena: ArenaAllocator = .init(allocator);
    errdefer arena.deinit();

    var buffer: [1024]u8 = undefined;
    var reader = f.reader(io, &buffer);
    const raw = try reader.interface.allocRemaining(arena.allocator(), .unlimited);
    const parsed = try std.json.parseFromSliceLeaky([]const Message, arena.allocator(), raw, .{});

    var list: std.ArrayList(Message) = try .initCapacity(allocator, parsed.len);
    errdefer list.deinit(allocator);
    try list.appendSlice(allocator, parsed);

    return .{ .arena = arena, .messages = list };
}

pub fn deinit(self: *Self) void {
    self.arena.deinit();
    self.messages.deinit(self.rawAllocator());
}

pub fn append(self: *Self, message: Message) !void {
    const role = try self.arena.allocator().dupe(u8, message.role);
    const content = try self.arena.allocator().dupe(u8, message.content);
    try self.messages.append(self.rawAllocator(), .{
        .role = role,
        .content = content,
    });
}

pub fn saveToFile(self: *const Self, io: Io, path: []const u8) !void {
    const f = try Io.Dir.cwd().createFile(io, path, .{});
    defer f.close(io);

    const serialization = try self.rawAllocator().print("{f}", .{std.json.fmt(self.messages.items, .{})});
    defer self.rawAllocator().free(serialization);

    var buffer: [1024]u8 = undefined;
    var writer = f.writer(io, &buffer);
    return writer.interface.writeAll(serialization);
}

fn rawAllocator(self: *const Self) Allocator {
    return self.arena.child_allocator;
}
