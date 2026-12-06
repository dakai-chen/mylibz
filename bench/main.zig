const std = @import("std");

pub fn main(init: std.process.Init) !void {
    try @import("cases/json_decode.zig").bench(init.gpa, init.io);
    try @import("cases/json.zig").bench(init.gpa, init.io);
}
