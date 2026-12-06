const std = @import("std");
const Allocator = std.mem.Allocator;

const local = @import("local");

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;

    const users = @as([]const User, &.{
        .{ .id = 0, .username = "cdk" },
        .{ .id = 1, .username = "zyy" },
        .{ .id = 2, .username = "xsl" },
        .{ .id = 3, .username = "cby" },
    });

    const user_infos = @as([]const UserInfo, &.{
        .{ .uid = 0, .phone = "1", .address = "a" },
        .{ .uid = 1, .phone = "2", .address = "b" },
        .{ .uid = 2, .phone = "3", .address = "c" },
        .{ .uid = 3, .phone = "4", .address = "d" },
    });

    var buf: [users.len]Out = undefined;
    const items = try local.hashJoin(@as(JoinContext, .{}), allocator, users, user_infos, &buf);

    for (items) |item| {
        std.debug.print("{any}\n", .{item});
    }
}

pub const User = struct {
    id: i64,
    username: []const u8,
};

pub const UserInfo = struct {
    uid: i64,
    phone: []const u8,
    address: []const u8,
};

pub const Out = struct {
    user: User,
    info: UserInfo,
};

pub const JoinContext = struct {
    pub const Left = User;
    pub const Right = UserInfo;
    pub const Output = Out;
    pub const Key = i64;
    pub const HashContext = std.hash_map.AutoContext(Key);

    pub fn lkey(_: JoinContext, user: *const Left) !?Key {
        return user.id;
    }

    pub fn rkey(_: JoinContext, info: *const Right) !?Key {
        return info.uid;
    }

    pub fn combine(_: JoinContext, user: *const Left, infos: []const *const Right) !?Output {
        std.debug.assert(infos.len == 0 or infos.len == 1);
        if (infos.len == 0) return null;
        const info = infos[0];
        return .{ .user = user.*, .info = info.* };
    }
};
