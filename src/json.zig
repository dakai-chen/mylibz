const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;

pub fn pointerComptime(value: *const Value, comptime path: []const u8) ?*const Value {
    if (path.len == 0) return value;
    if (path[0] != '/') @compileError("json path must start with '/'");

    const segments = comptime blk: {
        var list: []const []const u8 = &.{};
        var iter = std.mem.splitScalar(u8, path[1..], '/');
        while (iter.next()) |seg| {
            list = list ++ @as([]const []const u8, &.{comptimeDecode(seg)});
        }
        break :blk list;
    };

    var p = value;
    inline for (segments) |key| {
        p = step(p, key) orelse return null;
    }
    return p;
}

pub fn pointer(allocator: Allocator, value: *const Value, path: []const u8) (error{InvalidPath} || Allocator.Error)!?*const Value {
    if (path.len == 0) return value;
    if (path[0] != '/') return error.InvalidPath;

    var p = value;
    var iter = std.mem.splitScalar(u8, path[1..], '/');
    while (iter.next()) |seg| {
        const decoded = try decode(allocator, seg);
        defer if (decoded.owned) |buf| allocator.free(buf);
        p = step(p, decoded.key) orelse return null;
    }
    return p;
}

fn step(value: *const Value, key: []const u8) ?*const Value {
    return switch (value.*) {
        .object => |*obj| obj.getPtr(key),
        .array => |arr| blk: {
            if (key.len == 0) break :blk null;
            if (key.len > 1 and key[0] == '0') break :blk null;
            // RFC 6901: 数组索引只能由 ASCII 数字组成，禁止符号、下划线等非数字字符。
            // std.fmt.parseInt 会接受前导 +/- 和下划线分隔符，因此先做纯数字校验。
            for (key) |c| if (!std.ascii.isDigit(c)) break :blk null;
            const idx = std.fmt.parseInt(usize, key, 10) catch break :blk null;
            if (idx >= arr.items.len) break :blk null;
            break :blk &arr.items[idx];
        },
        else => null,
    };
}

const Decoded = struct {
    key: []const u8,
    owned: ?[]u8,
};

/// 解码 JSON Pointer 段中的转义序列（`~0` -> `~`，`~1` -> `/`）。
///
/// 契约：当 `seg` 不含 `~` 时，直接返回原切片，保证不分配内存。
fn decode(allocator: Allocator, seg: []const u8) (error{InvalidPath} || Allocator.Error)!Decoded {
    var seg_i = std.mem.findScalar(u8, seg, '~') orelse return .{ .key = seg, .owned = null };
    if (seg_i + 1 >= seg.len) return error.InvalidPath;

    const buf = try allocator.alloc(u8, seg.len - 1);
    errdefer allocator.free(buf);

    var buf_i = seg_i;
    buf[buf_i] = switch (seg[seg_i + 1]) {
        '0' => '~',
        '1' => '/',
        else => return error.InvalidPath,
    };
    @memcpy(buf[0..buf_i], seg[0..seg_i]);
    seg_i += 2;
    buf_i += 1;

    while (seg_i < seg.len) : ({
        seg_i += 1;
        buf_i += 1;
    }) {
        if (seg[seg_i] == '~') {
            if (seg_i + 1 >= seg.len) return error.InvalidPath;
            seg_i += 1;
            buf[buf_i] = switch (seg[seg_i]) {
                '0' => '~',
                '1' => '/',
                else => return error.InvalidPath,
            };
        } else {
            buf[buf_i] = seg[seg_i];
        }
    }
    return .{ .key = buf[0..buf_i], .owned = buf };
}

fn decodeLong(allocator: Allocator, seg: []const u8) (error{InvalidPath} || Allocator.Error)!Decoded {
    var seg_e: usize = std.mem.findScalar(u8, seg, '~') orelse return .{ .key = seg, .owned = null };
    if (seg_e + 1 >= seg.len) return error.InvalidPath;

    const buf = try allocator.alloc(u8, seg.len - 1);
    errdefer allocator.free(buf);

    var seg_s: usize = 0;
    var buf_s: usize = 0;
    while (true) {
        const lit = seg[seg_s..seg_e];
        buf[buf_s + lit.len] = switch (seg[seg_e + 1]) {
            '0' => '~',
            '1' => '/',
            else => return error.InvalidPath,
        };
        @memcpy(buf[buf_s..][0..lit.len], lit);

        buf_s += lit.len + 1;
        seg_s = seg_e + 2;
        seg_e = std.mem.findScalarPos(u8, seg, seg_s, '~') orelse break;
        if (seg_e + 1 >= seg.len) return error.InvalidPath;
    }

    const remaining = seg[seg_s..];
    @memcpy(buf[buf_s..][0..remaining.len], remaining);
    buf_s += remaining.len;

    return .{ .key = buf[0..buf_s], .owned = buf };
}

fn comptimeDecode(comptime path: []const u8) []const u8 {
    comptime {
        var unescaped: []const u8 = &.{};
        var p = path;
        while (std.mem.findScalar(u8, p, '~')) |i| {
            if (i + 1 >= p.len) @compileError("json path has dangling '~'");
            switch (p[i + 1]) {
                '0' => unescaped = unescaped ++ p[0..i] ++ "~",
                '1' => unescaped = unescaped ++ p[0..i] ++ "/",
                else => @compileError("json path has invalid escape, only ~0 and ~1 are allowed"),
            }
            p = p[i + 2 ..];
        }
        return unescaped ++ p;
    }
}

test "pointerComptime resolves root, object, and array paths" {
    const parsed = try std.json.parseFromSlice(Value, std.testing.allocator,
        \\{"user":{"name":"Kimi","roles":["admin","dev"],"active":true}}
    , .{});
    defer parsed.deinit();

    const root = &parsed.value;
    try std.testing.expect(pointerComptime(root, "").? == root);
    try std.testing.expectEqualStrings("Kimi", pointerComptime(root, "/user/name").?.string);
    try std.testing.expectEqualStrings("dev", pointerComptime(root, "/user/roles/1").?.string);
    try std.testing.expect(pointerComptime(root, "/user/active").?.bool);
}

test "pointerComptime returns null for invalid paths" {
    const parsed = try std.json.parseFromSlice(Value, std.testing.allocator,
        \\{"items":[10,20]}
    , .{});
    defer parsed.deinit();

    const root = &parsed.value;
    try std.testing.expect(pointerComptime(root, "/missing") == null);
    try std.testing.expect(pointerComptime(root, "/items/2") == null);
    try std.testing.expect(pointerComptime(root, "/items/not-a-number") == null);
    try std.testing.expect(pointerComptime(root, "/items/0/value") == null);
}

test "pointerComptime resolves escaped keys" {
    const parsed = try std.json.parseFromSlice(Value, std.testing.allocator,
        \\{"a/b":{"a~b":{"a~1b":1}},"a~b":2}
    , .{});
    defer parsed.deinit();

    const root = &parsed.value;
    try std.testing.expectEqual(@as(i64, 1), pointerComptime(root, "/a~1b/a~0b/a~01b").?.integer);
    try std.testing.expectEqual(@as(i64, 2), pointerComptime(root, "/a~0b").?.integer);
}

test "pointerComptime rejects array indices with leading zeros" {
    const parsed = try std.json.parseFromSlice(Value, std.testing.allocator,
        \\{"items":[10,20]}
    , .{});
    defer parsed.deinit();

    const root = &parsed.value;
    try std.testing.expectEqual(@as(i64, 10), pointerComptime(root, "/items/0").?.integer);
    try std.testing.expect(pointerComptime(root, "/items/01") == null);
    try std.testing.expect(pointerComptime(root, "/items/00") == null);
}

test "pointerComptime treats leading-zero segment as object key" {
    const parsed = try std.json.parseFromSlice(Value, std.testing.allocator,
        \\{"01":1,"01x":2}
    , .{});
    defer parsed.deinit();

    const root = &parsed.value;
    try std.testing.expectEqual(@as(i64, 1), pointerComptime(root, "/01").?.integer);
    try std.testing.expectEqual(@as(i64, 2), pointerComptime(root, "/01x").?.integer);
}

test "pointer resolves paths with and without escapes" {
    const parsed = try std.json.parseFromSlice(Value, std.testing.allocator,
        \\{"user":{"name":"Kimi","roles":["admin","dev"]},"a/b":1,"a~b":2}
    , .{});
    defer parsed.deinit();

    const root = &parsed.value;
    const root_result = try pointer(std.testing.allocator, root, "");
    try std.testing.expect(root_result == root);
    try std.testing.expectEqualStrings("Kimi", (try pointer(std.testing.allocator, root, "/user/name")).?.string);
    try std.testing.expectEqualStrings("dev", (try pointer(std.testing.allocator, root, "/user/roles/1")).?.string);
    try std.testing.expectEqual(@as(i64, 1), (try pointer(std.testing.allocator, root, "/a~1b")).?.integer);
    try std.testing.expectEqual(@as(i64, 2), (try pointer(std.testing.allocator, root, "/a~0b")).?.integer);
}

test "pointer raises InvalidPath for malformed paths" {
    const parsed = try std.json.parseFromSlice(Value, std.testing.allocator,
        \\{"items":[10,20]}
    , .{});
    defer parsed.deinit();

    const root = &parsed.value;
    try std.testing.expectError(error.InvalidPath, pointer(std.testing.allocator, root, "items"));
    try std.testing.expectError(error.InvalidPath, pointer(std.testing.allocator, root, "/a~2b"));
    try std.testing.expectError(error.InvalidPath, pointer(std.testing.allocator, root, "/a~"));
}

test "pointer returns null for data mismatches" {
    const parsed = try std.json.parseFromSlice(Value, std.testing.allocator,
        \\{"items":[10,20]}
    , .{});
    defer parsed.deinit();

    const root = &parsed.value;
    try std.testing.expect(try pointer(std.testing.allocator, root, "/missing") == null);
    try std.testing.expect(try pointer(std.testing.allocator, root, "/items/2") == null);
    try std.testing.expect(try pointer(std.testing.allocator, root, "/items/x") == null);
    try std.testing.expect(try pointer(std.testing.allocator, root, "/items/01") == null);
    try std.testing.expect(try pointer(std.testing.allocator, root, "/items/0/value") == null);
}

test "pointer allocates only for escaped segments" {
    const parsed = try std.json.parseFromSlice(Value, std.testing.allocator,
        \\{"items":[10,20],"a/b":1}
    , .{});
    defer parsed.deinit();

    const root = &parsed.value;
    try std.testing.expect((try pointer(.failing, root, "/items")) != null);
    try std.testing.expect(try pointer(.failing, root, "/missing") == null);
    try std.testing.expectError(error.OutOfMemory, pointer(.failing, root, "/a~1b"));
}

test "pointer rejects non-digit array index tokens" {
    const parsed = try std.json.parseFromSlice(Value, std.testing.allocator,
        \\{"items":[0,1,2,10,11]}
    , .{});
    defer parsed.deinit();

    const root = &parsed.value;
    // RFC 6901: 数组索引只能由数字组成；+/- 前缀和 _ 分隔符均非法，必须返回 null。
    const invalid = [_][]const u8{
        "/items/+0",  "/items/-0",   "/items/+1",
        "/items/1_0", "/items/1__0", "/items/-1",
        "/items/+10",
    };
    for (invalid) |path| {
        try std.testing.expect((try pointer(std.testing.allocator, root, path)) == null);
    }

    // 合法索引不受影响
    try std.testing.expectEqual(@as(i64, 0), (try pointer(std.testing.allocator, root, "/items/0")).?.integer);
    try std.testing.expectEqual(@as(i64, 10), (try pointer(std.testing.allocator, root, "/items/3")).?.integer);
}

test "pointerComptime rejects non-digit array index tokens" {
    const parsed = try std.json.parseFromSlice(Value, std.testing.allocator,
        \\{"items":[0,1,2,10,11]}
    , .{});
    defer parsed.deinit();

    const root = &parsed.value;
    try std.testing.expect(pointerComptime(root, "/items/+0") == null);
    try std.testing.expect(pointerComptime(root, "/items/-0") == null);
    try std.testing.expect(pointerComptime(root, "/items/+1") == null);
    try std.testing.expect(pointerComptime(root, "/items/1_0") == null);
    try std.testing.expect(pointerComptime(root, "/items/1__0") == null);
    try std.testing.expectEqual(@as(i64, 10), pointerComptime(root, "/items/3").?.integer);
}
