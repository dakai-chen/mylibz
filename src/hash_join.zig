const std = @import("std");
const Allocator = std.mem.Allocator;

pub fn hashJoin(
    context: anytype,
    allocator: Allocator,
    litems: []const @TypeOf(context).Left,
    ritems: []const @TypeOf(context).Right,
    buf: []@TypeOf(context).Output,
) ![]@TypeOf(context).Output {
    const Context = @TypeOf(context);
    const HashMap = std.HashMapUnmanaged(
        Context.Key,
        std.ArrayList(*const Context.Right),
        Context.HashContext,
        std.hash_map.default_max_load_percentage,
    );

    std.debug.assert(litems.len <= buf.len);

    var map: HashMap = .empty;
    try map.ensureTotalCapacity(allocator, blk: {
        break :blk std.math.cast(HashMap.Size, ritems.len) orelse return error.OutOfMemory;
    });

    defer {
        var iter = map.valueIterator();
        while (iter.next()) |list| list.deinit(allocator);
        map.deinit(allocator);
    }

    for (ritems) |*ritem| {
        const key = try context.rkey(ritem) orelse continue;
        const entry = try map.getOrPut(allocator, key);
        if (!entry.found_existing) {
            errdefer _ = map.remove(key);
            entry.value_ptr.* = try .initCapacity(allocator, 1);
        }
        try entry.value_ptr.append(allocator, ritem);
    }

    var i: usize = 0;
    for (litems) |*litem| {
        const key = try context.lkey(litem) orelse continue;
        const matches: []const *const Context.Right = if (map.getPtr(key)) |list| list.items else &.{};
        const oitem = try context.combine(litem, matches) orelse continue;
        buf[i] = oitem;
        i += 1;
    }

    return buf[0..i];
}

test "hashJoin basic" {
    const User = struct {
        id: i64,
        name: []const u8,
    };

    const Info = struct {
        uid: i64,
        phone: []const u8,
        address: []const u8,
    };

    const UserWithInfo = struct {
        id: i64,
        name: []const u8,
        phone: []const u8,
        address: []const u8,
    };

    const Context = struct {
        pub const Left = User;
        pub const Right = Info;
        pub const Output = UserWithInfo;
        pub const Key = i64;
        pub const HashContext = std.hash_map.AutoContext(Key);

        pub fn lkey(_: @This(), user: *const Left) !?Key {
            return user.id;
        }

        pub fn rkey(_: @This(), info: *const Right) !?Key {
            return info.uid;
        }

        pub fn combine(_: @This(), user: *const Left, infos: []const *const Right) !?Output {
            if (infos.len == 0) return null;
            const info = infos[0];
            return .{
                .id = user.id,
                .name = user.name,
                .phone = info.phone,
                .address = info.address,
            };
        }
    };

    const users = @as([]const User, &.{
        .{ .id = 0, .name = "ZhangSan" },
        .{ .id = 1, .name = "LiSi" },
        .{ .id = 2, .name = "WangWu" },
    });

    const infos = @as([]const Info, &.{
        .{ .uid = 0, .phone = "13800138000", .address = "Beijing" },
        .{ .uid = 1, .phone = "13900139000", .address = "Shanghai" },
        .{ .uid = 2, .phone = "13700137000", .address = "Guangzhou" },
    });

    var buf: [users.len]UserWithInfo = undefined;
    const outputs = try hashJoin(@as(Context, .{}), std.testing.allocator, users, infos, &buf);

    try std.testing.expectEqual(3, outputs.len);
}
