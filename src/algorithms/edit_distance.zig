const std = @import("std");
const Allocator = std.mem.Allocator;

pub fn distance(comptime T: type, ctx: anytype, to: []const T, from: []const T, cache: *EditDistanceCache) error{Overflow}!usize {
    std.debug.assert(to.len < cache.cols and from.len < cache.rows);
    cache.reset();
    return distanceIterative(T, ctx, to, from, cache);
}

fn distanceRecursive(comptime T: type, ctx: anytype, to: []const T, from: []const T, cache: *EditDistanceCache) error{Overflow}!usize {
    if (cache.get(to.len, from.len)) |d| return d;
    if (to.len == 0 or from.len == 0) {
        const d = @max(to.len, from.len);
        cache.set(to.len, from.len, d);
        return d;
    }

    const ins = try std.math.add(usize, try distanceRecursive(T, ctx, to[1..], from, cache), 1);
    const del = try std.math.add(usize, try distanceRecursive(T, ctx, to, from[1..], cache), 1);
    const nop = if (ctx.eql(&to[0], &from[0]))
        try distanceRecursive(T, ctx, to[1..], from[1..], cache)
    else
        std.math.maxInt(usize);

    const d = @min(ins, del, nop);
    cache.set(to.len, from.len, d);
    return d;
}

fn distanceIterative(comptime T: type, ctx: anytype, to: []const T, from: []const T, cache: *EditDistanceCache) error{Overflow}!usize {
    for (0..to.len + 1) |to_len| cache.set(to_len, 0, to_len);
    for (0..from.len + 1) |from_len| cache.set(0, from_len, from_len);

    for (1..to.len + 1) |suffix_to_len| {
        for (1..from.len + 1) |suffix_from_len| {
            const ins = try std.math.add(usize, cache.get(suffix_to_len - 1, suffix_from_len).?, 1);
            const del = try std.math.add(usize, cache.get(suffix_to_len, suffix_from_len - 1).?, 1);
            const nop = if (ctx.eql(&to[to.len - suffix_to_len], &from[from.len - suffix_from_len]))
                cache.get(suffix_to_len - 1, suffix_from_len - 1).?
            else
                std.math.maxInt(usize);
            cache.set(suffix_to_len, suffix_from_len, @min(ins, del, nop));
        }
    }

    return cache.get(to.len, from.len).?;
}

pub const EditDistanceCache = struct {
    cols: usize, // to
    rows: usize, // from
    buf: []?usize,

    pub fn initBuffer(buf: []?usize, to_len: usize, from_len: usize) EditDistanceCache {
        const l = layout(to_len, from_len) catch @panic("Overflow");
        std.debug.assert(buf.len >= l.size);
        return .{ .cols = l.cols, .rows = l.rows, .buf = buf[0..l.size] };
    }

    pub fn initAlloc(allocator: Allocator, to_len: usize, from_len: usize) Allocator.Error!EditDistanceCache {
        const l = layout(to_len, from_len) catch return Allocator.Error.OutOfMemory;
        const buf = try allocator.alloc(?usize, l.size);
        return .{ .cols = l.cols, .rows = l.rows, .buf = buf };
    }

    pub fn deinit(self: *const EditDistanceCache, allocator: Allocator) void {
        allocator.free(self.buf);
    }

    pub fn set(self: *EditDistanceCache, to_len: usize, from_len: usize, d: usize) void {
        self.ptr(to_len, from_len).* = d;
    }

    pub fn get(self: *const EditDistanceCache, to_len: usize, from_len: usize) ?usize {
        return @constCast(self).ptr(to_len, from_len).*;
    }

    pub fn ptr(self: *EditDistanceCache, to_len: usize, from_len: usize) *?usize {
        std.debug.assert(to_len < self.cols and from_len < self.rows);
        return &self.buf[from_len * self.cols + to_len];
    }

    pub fn reset(self: *EditDistanceCache) void {
        @memset(self.buf, null);
    }

    pub fn calcBufferLen(to_len: usize, from_len: usize) error{Overflow}!usize {
        return (try layout(to_len, from_len)).size;
    }

    fn layout(to_len: usize, from_len: usize) error{Overflow}!Layout {
        const cols = try std.math.add(usize, to_len, 1);
        const rows = try std.math.add(usize, from_len, 1);
        const size = try std.math.mul(usize, cols, rows);
        return .{ .cols = cols, .rows = rows, .size = size };
    }

    const Layout = struct {
        cols: usize,
        rows: usize,
        size: usize,
    };
};

pub const EditDistanceBacktrack = struct {
    cache: *const EditDistanceCache,
    index: Index,

    const Index = struct {
        to: usize,
        from: usize,
    };

    pub const Operation = enum {
        ins,
        del,
        nop,
    };

    pub fn init(cache: *const EditDistanceCache, to_len: usize, from_len: usize) EditDistanceBacktrack {
        return .{
            .cache = cache,
            .index = .{ .to = to_len, .from = from_len },
        };
    }

    /// 返回把 `from` 变成 `to` 的操作序列
    pub fn next(self: *EditDistanceBacktrack) error{CacheCorrupted}!?Operation {
        if (self.index.to == 0 and self.index.from == 0) return null;
        if (self.index.to == 0) {
            self.index.from -= 1;
            return .del;
        }
        if (self.index.from == 0) {
            self.index.to -= 1;
            return .ins;
        }

        if (self.cache.get(self.index.to, self.index.from)) |cur| {
            if (cur > 0) {
                if (self.cache.get(self.index.to - 1, self.index.from)) |ins| if (cur - 1 == ins) {
                    self.index.to -= 1;
                    return .ins;
                };
                if (self.cache.get(self.index.to, self.index.from - 1)) |del| if (cur - 1 == del) {
                    self.index.from -= 1;
                    return .del;
                };
            }
            if (self.cache.get(self.index.to - 1, self.index.from - 1)) |nop| if (cur == nop) {
                self.index.to -= 1;
                self.index.from -= 1;
                return .nop;
            };
        }

        // ins/del/nop 三条路径都不命中，通常意味着 cache 不是由同一组 (to, from) 生成的，或已被修改。
        return error.CacheCorrupted;
    }
};

test "edit distance" {
    const text1 = "123";
    const text2 = "312";

    const buf_len = comptime try EditDistanceCache.calcBufferLen(text1.len, text2.len);
    var buf: [buf_len]?usize = undefined;
    var cache: EditDistanceCache = .initBuffer(&buf, text1.len, text2.len);

    const Context = struct {
        pub fn eql(_: @This(), a: *const u8, b: *const u8) bool {
            return a.* == b.*;
        }
    };

    const d = try distance(u8, @as(Context, .{}), text1, text2, &cache);
    try std.testing.expectEqual(2, d);

    var backtrack: EditDistanceBacktrack = .init(&cache, text1.len, text2.len);
    try std.testing.expectEqual(.del, try backtrack.next());
    try std.testing.expectEqual(.nop, try backtrack.next());
    try std.testing.expectEqual(.nop, try backtrack.next());
    try std.testing.expectEqual(.ins, try backtrack.next());
    try std.testing.expectEqual(null, try backtrack.next());
}
