const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const harness = @import("../harness.zig");
const report = @import("../report.zig");

pub fn bench(allocator: Allocator, io: Io) !void {
    const measure_options: harness.Options = .{ .iters = 2_000_000, .rounds = 5 };
    const report_options: report.Options = .{ .a_label = "A", .b_label = "B" };

    var rows: [cases.len]report.Row = undefined;
    for (cases, 0..) |*case, idx| {
        const ctx: Ctx = .{ .allocator = allocator, .case = case };
        rows[idx] = .{
            .name = case.name,
            .a = harness.measure(io, BenchA.run, ctx, measure_options),
            .b = harness.measure(io, BenchB.run, ctx, measure_options),
        };
    }

    var stdout_buf: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writer(io, &stdout_buf);
    defer stdout.flush() catch {};

    var note_buf: [160]u8 = undefined;
    const note = try std.fmt.bufPrint(
        &note_buf,
        "json decode: A = byte-wise, B = findScalarPos + memcpy\niters={d} rounds={d} allocator=GPA",
        .{ measure_options.iters, measure_options.rounds },
    );
    try report.print(&stdout.interface, report_options, note, &rows);
}

const Case = struct {
    name: []const u8,
    seg: []const u8,
};

const long_plain = blk: {
    var buf: [200]u8 = undefined;
    @memset(&buf, 'a');
    break :blk buf;
};
const long_escaped = blk: {
    const unit = "abcdefghij~1";
    var buf: [unit.len * 20]u8 = undefined;
    for (0..20) |k| @memcpy(buf[k * unit.len ..][0..unit.len], unit);
    break :blk buf;
};
const long_bad_escaped = blk: {
    const unit = "abcdefghij~2";
    var buf: [unit.len * 20]u8 = undefined;
    for (0..20) |k| @memcpy(buf[k * unit.len ..][0..unit.len], unit);
    break :blk buf;
};
const long_sparse = blk: {
    var buf: [1000]u8 = undefined;
    @memset(&buf, 'a');
    buf[100] = '~';
    buf[101] = '1';
    buf[500] = '~';
    buf[501] = '0';
    break :blk buf;
};

const cases = @as([]const Case, &.{
    .{ .name = "no-escape (valid)", .seg = "user_profile_name" },
    .{ .name = "escape (valid)", .seg = "a~1b~0c~1d" },
    .{ .name = "bad-escape dangling ~ (invalid)", .seg = "a~0b~" },
    .{ .name = "bad-escape (invalid)", .seg = "a~2b" },
    .{ .name = "long no-escape (valid)", .seg = &long_plain },
    .{ .name = "long escaped (valid)", .seg = &long_escaped },
    .{ .name = "long bad-escaped (invalid)", .seg = &long_bad_escaped },
    .{ .name = "long escaped sparse (valid)", .seg = &long_sparse },
});

const Ctx = struct {
    allocator: Allocator,
    case: *const Case,
};

pub const BenchA = struct {
    /// 被测函数的包装：负责错误处理与结果释放，返回值只需阻止优化。
    fn run(ctx: Ctx) void {
        const r = decode(ctx.allocator, ctx.case.seg) catch return;
        std.mem.doNotOptimizeAway(r.key);
        if (r.owned) |b| ctx.allocator.free(b);
    }

    const Decoded = struct {
        key: []const u8,
        owned: ?[]u8,
    };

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
};

pub const BenchB = struct {
    fn run(ctx: Ctx) void {
        const r = decode(ctx.allocator, ctx.case.seg) catch return;
        std.mem.doNotOptimizeAway(r.key);
        if (r.owned) |b| ctx.allocator.free(b);
    }

    const Decoded = struct {
        key: []const u8,
        owned: ?[]u8,
    };

    fn decode(allocator: Allocator, seg: []const u8) (error{InvalidPath} || Allocator.Error)!Decoded {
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
};
