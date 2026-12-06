//! 极简微基准框架。
//!
//! 只抽出一件事：把「热身 + 多轮计时 + 统计」这段重复逻辑收拢到一处。
//! 被测代码通过单个 `context` 参数传入，返回值仅用于阻止编译器优化掉调用。

const std = @import("std");
const Io = std.Io;

/// 采样轮数上限（样本存放在栈上固定数组，避免为 bench 引入分配器）。
pub const max_rounds: usize = 64;

pub const Options = struct {
    /// 每轮计时迭代次数。
    iters: usize = 2_000_000,
    /// 计时轮数，需在 1..=max_rounds 范围内。
    rounds: usize = 5,
    /// 热身迭代次数 = iters / warmup_divisor。
    warmup_divisor: usize = 10,
};

/// 多轮采样的统计结果，单位均为纳秒/次。
pub const Stats = struct {
    /// 最小的单次耗时
    min: f64,
    /// 最大的单次耗时
    max: f64,
    /// 算术平均
    mean: f64,
    /// 中位数
    median: f64,
    /// 95% 的样本耗时小于这个值
    p95: f64,
    /// 标准差
    stddev: f64,

    /// 配合 `"{f}"` 使用，输出一行紧凑的统计摘要。
    pub fn format(self: Stats, writer: *Io.Writer) Io.Writer.Error!void {
        try writer.print(
            "min {d:.2}  med {d:.2}  mean {d:.2}  p95 {d:.2}  max {d:.2}  sd {d:.2}ns",
            .{ self.min, self.median, self.mean, self.p95, self.max, self.stddev },
        );
    }

    fn fromSamples(samples: []f64) Stats {
        sortAscending(samples);

        var sum: f64 = 0;
        for (samples) |s| sum += s;
        const mean = sum / @as(f64, @floatFromInt(samples.len));

        var sq_sum: f64 = 0;
        for (samples) |s| {
            const d = s - mean;
            sq_sum += d * d;
        }

        return .{
            .min = samples[0],
            .max = samples[samples.len - 1],
            .mean = mean,
            .median = percentile(samples, 50),
            .p95 = percentile(samples, 95),
            .stddev = @sqrt(sq_sum / @as(f64, @floatFromInt(samples.len))),
        };
    }
};

/// 重复调用 `f(context)`，返回各轮单次耗时的统计结果。
///
/// `f` 必须是单参数函数；需要多个输入时用一个结构体承载。
pub fn measure(io: Io, comptime f: anytype, context: anytype, options: Options) Stats {
    std.debug.assert(options.rounds > 0 and options.rounds <= max_rounds);

    const warmup_iters = options.iters / options.warmup_divisor;
    for (0..warmup_iters) |_| keep(f(context));

    var samples: [max_rounds]f64 = undefined;
    var round: usize = 0;
    while (round < options.rounds) : (round += 1) {
        const t0 = Io.Clock.Timestamp.now(io, .awake);
        for (0..options.iters) |_| keep(f(context));
        const t1 = Io.Clock.Timestamp.now(io, .awake);

        const ns: f64 = @floatFromInt(t0.durationTo(t1).raw.nanoseconds);
        samples[round] = ns / @as(f64, @floatFromInt(options.iters));
    }
    return Stats.fromSamples(samples[0..options.rounds]);
}

/// 最近秩（nearest-rank）百分位，输入须已升序。
fn percentile(sorted: []const f64, percent: f64) f64 {
    if (sorted.len == 1) return sorted[0];
    const rank = @ceil(percent / 100.0 * @as(f64, @floatFromInt(sorted.len)));
    const idx: usize = @intFromFloat(rank);
    return sorted[if (idx == 0) 0 else idx - 1];
}

/// 样本量很小（≤ max_rounds），插入排序足够且不依赖 std 的版本差异。
fn sortAscending(samples: []f64) void {
    var i: usize = 1;
    while (i < samples.len) : (i += 1) {
        const v = samples[i];
        var j = i;
        while (j > 0 and samples[j - 1] > v) : (j -= 1) samples[j] = samples[j - 1];
        samples[j] = v;
    }
}

/// 阻止编译器把调用优化掉；`void` 直接忽略。
inline fn keep(result: anytype) void {
    if (@TypeOf(result) != void) std.mem.doNotOptimizeAway(result);
}
