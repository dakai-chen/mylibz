const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const harness = @import("../harness.zig");
const report = @import("../report.zig");

const local = @import("local");

pub fn bench(allocator: Allocator, io: Io) !void {
    _ = allocator;
    _ = io;
}
