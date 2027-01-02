const Self = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const History = @import("History.zig");

allocator: Allocator,
mutex: Io.Mutex,
sessions: std.StringHashMap(*Session),

const Session = struct {
    is_used: bool,
    history: History,

    pub fn deinit(self: *Session) void {
        self.history.deinit();
    }
};

pub fn init(allocator: Allocator) Self {
    return .{
        .allocator = allocator,
        .mutex = .init,
        .sessions = .init(allocator),
    };
}

pub fn deinit(self: *Self) void {
    var iter = self.sessions.iterator();
    while (iter.next()) |entry| {
        std.debug.assert(!entry.value_ptr.*.is_used);
        entry.value_ptr.*.deinit();
        self.allocator.free(entry.key_ptr.*);
        self.allocator.destroy(entry.value_ptr.*);
    }
    self.sessions.deinit();
}

/// 会话已存在时返回 `error.SessionExists`，失败时 history 仍归调用方所有
pub fn addSession(self: *Self, io: Io, name: []const u8, history: History) !void {
    try self.mutex.lock(io);
    defer self.mutex.unlock(io);

    if (self.sessions.contains(name)) return error.SessionExists;

    const name_owned = try self.allocator.dupe(u8, name);
    errdefer self.allocator.free(name_owned);

    const session = try self.allocator.create(Session);
    errdefer self.allocator.destroy(session);
    session.is_used = false;
    session.history = history;

    try self.sessions.put(name_owned, session);
}

/// 会话如果被占用，返回 `error.SessionInUse`
pub fn lockSession(self: *Self, io: Io, name: []const u8) !?*History {
    try self.mutex.lock(io);
    defer self.mutex.unlock(io);

    const session = self.sessions.get(name) orelse return null;
    if (session.is_used) return error.SessionInUse;

    session.is_used = true;
    return &session.history;
}

pub fn unlockSession(self: *Self, io: Io, name: []const u8) error{SessionNotFound}!void {
    self.mutex.lockUncancelable(io);
    defer self.mutex.unlock(io);

    const session = self.sessions.get(name) orelse return error.SessionNotFound;
    session.is_used = false;
}

pub fn removeSession(self: *Self, io: Io, name: []const u8) !?History {
    try self.mutex.lock(io);
    defer self.mutex.unlock(io);

    const session = self.sessions.get(name) orelse return null;
    if (session.is_used) return error.SessionInUse;

    const kv = self.sessions.fetchRemove(name).?;
    defer {
        self.allocator.destroy(kv.value);
        self.allocator.free(kv.key);
    }
    return kv.value.*.history;
}
