//! 极简 A/B 对比报告：把多组 `harness.Stats` 渲染成多维表格（英文输出）。
//!
//! 两阶段：先遍历全部数据算出列宽与每行单位，再统一输出，保证任何数值都不会溢出列宽。
//! 只负责呈现，不做测量；测量交给 `harness.measure`。

const std = @import("std");
const Io = std.Io;
const harness = @import("harness.zig");

pub const Stats = harness.Stats;

pub const Options = struct {
    a_label: []const u8 = "A",
    b_label: []const u8 = "B",
    /// |Δ min| 不超过该百分比时视为持平。
    tie_percent: f64 = 2.0,
    /// 相对柱长（字符数）。
    bar_width: usize = 20,
    /// case 列最小宽度；实际宽度取内容与表头的较大者。
    min_name_width: usize = 0,
    /// 单个数值列最小宽度（含 2 字符单位）；实际宽度取内容与表头的较大者。
    min_value_width: usize = 0,
};

pub const Row = struct {
    name: []const u8,
    a: Stats,
    b: Stats,
};

const Unit = struct {
    scale: f64,
    label: []const u8,
};

const Layout = struct {
    name: usize,
    impl: usize,
    cell: usize,
    bar: usize,

    /// 一行数据的总字符宽度（不含行末结论）。
    fn total(self: Layout) usize {
        return self.name + self.impl + 6 * self.cell + self.bar + 11;
    }
};

/// 打印完整报告。`note` 用于说明迭代次数、分配器等配置。
pub fn print(w: *Io.Writer, options: Options, note: []const u8, rows: []const Row) Io.Writer.Error!void {
    const layout = computeLayout(options, rows);

    try w.print("{s}\n\n", .{note});
    try printHeader(w, layout);
    try separator(w, layout);
    for (rows) |r| {
        try printCase(w, options, layout, r);
        try separator(w, layout);
    }
    try printSummary(w, options, layout, rows);
}

/// 第一遍：所有内容（数值长度、Δ 长度、名字长度、标签长度）决定列宽。
fn computeLayout(options: Options, rows: []const Row) Layout {
    var name: usize = @max(@max(options.min_name_width, "case".len), 1);
    const impl: usize = @max(@max("impl".len, options.a_label.len), options.b_label.len);

    var digit: usize = 0;
    var delta: usize = 0;

    for (rows) |r| {
        name = @max(name, r.name.len);
        const unit = unitFor(@max(r.a.max, r.b.max));
        for ([2]Stats{ r.a, r.b }) |s| {
            for (0..6) |k| digit = @max(digit, numLen(dimAt(s, k) / unit.scale));
        }
        for (0..6) |k| delta = @max(delta, deltaLen(dimAt(r.a, k), dimAt(r.b, k)));
    }

    const cell = @max(@max(options.min_value_width, digit + 2), @max(delta, "mean".len));
    return .{ .name = name, .impl = impl, .cell = cell, .bar = options.bar_width };
}

fn printHeader(w: *Io.Writer, layout: Layout) Io.Writer.Error!void {
    try w.print(
        "{[case]s:<[nw]} {[impl]s:>[iw]}",
        .{ .case = "case", .nw = layout.name, .impl = "impl", .iw = layout.impl },
    );
    const heads = [6][]const u8{ "min", "med", "mean", "p95", "max", "sd" };
    for (heads) |h| try w.print(" {[h]s:>[cw]}", .{ .h = h, .cw = layout.cell });
    try w.print("  {s}\n", .{"min bar"});
}

fn printCase(w: *Io.Writer, options: Options, layout: Layout, r: Row) Io.Writer.Error!void {
    const peak = @max(r.a.min, r.b.min);
    const unit = unitFor(@max(r.a.max, r.b.max));
    const delta = pct(r.a.min, r.b.min);

    var verdict_buf: [64]u8 = undefined;
    const verdict = verdictText(&verdict_buf, options, delta);

    try printStats(w, layout, r.name, options.a_label, r.a, peak, unit);
    try printStats(w, layout, "", options.b_label, r.b, peak, unit);
    try printDelta(w, layout, r, verdict);
}

fn printStats(
    w: *Io.Writer,
    layout: Layout,
    name: []const u8,
    label: []const u8,
    s: Stats,
    peak: f64,
    unit: Unit,
) Io.Writer.Error!void {
    var bar_buf: [128]u8 = undefined;
    const bar = fmtBar(bar_buf[0..], s.min, peak, layout.bar);

    try w.print(
        "{[name]s:<[nw]} {[label]s:>[iw]}",
        .{ .name = name, .nw = layout.name, .label = label, .iw = layout.impl },
    );
    for (0..6) |k| {
        try w.print(
            " {[value]d:>[dw].2}{[unit]s:>2}",
            .{ .value = dimAt(s, k) / unit.scale, .dw = layout.cell - 2, .unit = unit.label },
        );
    }
    try w.print("  |{[bar]s}|\n", .{ .bar = bar });
}

/// 每个统计维度都给出 B 相对 A 的百分比变化，结论写在行末。
fn printDelta(w: *Io.Writer, layout: Layout, r: Row, verdict: []const u8) Io.Writer.Error!void {
    try w.print(
        "{[name]s:<[nw]} {[label]s:>[iw]}",
        .{ .name = "", .nw = layout.name, .label = "d%", .iw = layout.impl },
    );
    for (0..6) |k| {
        var buf: [32]u8 = undefined;
        const d = pct(dimAt(r.a, k), dimAt(r.b, k));
        const text = std.fmt.bufPrint(&buf, "{s}{d:.1}%", .{ if (d >= 0) "+" else "", d }) catch "?";
        try w.print(" {[text]s:>[cw]}", .{ .text = text, .cw = layout.cell });
    }
    try w.print(
        "  {[pad]s:>[pw]} {[verdict]s}\n",
        .{ .pad = "", .pw = layout.bar + 1, .verdict = verdict },
    );
}

fn printSummary(w: *Io.Writer, options: Options, layout: Layout, rows: []const Row) Io.Writer.Error!void {
    var a_wins: usize = 0;
    var b_wins: usize = 0;
    var ties: usize = 0;

    try w.print("\nfaster (|d min| > {d:.0}%)\n", .{options.tie_percent});
    for (rows) |r| {
        const delta = pct(r.a.min, r.b.min);
        if (@abs(delta) <= options.tie_percent) {
            ties += 1;
            continue;
        }
        const unit = unitFor(@max(r.a.max, r.b.max));
        const winner, const loser, const win_val, const lose_val = if (delta < 0)
            .{ options.b_label, options.a_label, r.b.min, r.a.min }
        else
            .{ options.a_label, options.b_label, r.a.min, r.b.min };
        if (delta < 0) {
            b_wins += 1;
        } else {
            a_wins += 1;
        }

        try w.print(
            "  {[name]s:<[nw]} {[who]s:>3} {[pct]d:>6.1}%   {[w]s} {[wv]d:[dw].2}{[u]s} < {[l]s} {[lv]d:[dw].2}{[u]s}\n",
            .{
                .name = r.name,
                .nw = layout.name,
                .who = winner,
                .pct = @abs(delta),
                .w = winner,
                .wv = win_val / unit.scale,
                .l = loser,
                .lv = lose_val / unit.scale,
                .u = unit.label,
                .dw = layout.cell - 2,
            },
        );
    }

    if (ties > 0) {
        try w.print("\nties (|d min| <= {d:.0}%)\n", .{options.tie_percent});
        for (rows) |r| {
            if (@abs(pct(r.a.min, r.b.min)) > options.tie_percent) continue;
            try w.print("  {s}\n", .{r.name});
        }
    }

    try w.print(
        "\nsummary: {s} wins {d}, {s} wins {d}, ties {d} (of {d} cases)\n",
        .{ options.b_label, b_wins, options.a_label, a_wins, ties, rows.len },
    );
}

fn separator(w: *Io.Writer, layout: Layout) Io.Writer.Error!void {
    var line: [512]u8 = undefined;
    const n = @min(layout.total(), line.len);
    @memset(line[0..n], '-');
    try w.writeAll(line[0..n]);
    try w.writeByte('\n');
}

/// 以两者 min 的较大者为满格，画出相对柱长（越短越快）。
fn fmtBar(buf: []u8, value: f64, peak: f64, width: usize) []const u8 {
    std.debug.assert(width <= buf.len);
    const ratio = if (peak <= 0) 0 else @min(value / peak, 1.0);
    const filled: usize = @intFromFloat(@round(ratio * @as(f64, @floatFromInt(width))));
    var i: usize = 0;
    while (i < filled) : (i += 1) buf[i] = '#';
    while (i < width) : (i += 1) buf[i] = '.';
    return buf[0..width];
}

/// 按量级选单位，保证换算后的数值不超过三位整数。
fn unitFor(peak: f64) Unit {
    if (peak < 1e3) return .{ .scale = 1, .label = "ns" };
    if (peak < 1e6) return .{ .scale = 1e3, .label = "us" };
    if (peak < 1e9) return .{ .scale = 1e6, .label = "ms" };
    return .{ .scale = 1e9, .label = "s" };
}

fn dimAt(s: Stats, i: usize) f64 {
    return switch (i) {
        0 => s.min,
        1 => s.median,
        2 => s.mean,
        3 => s.p95,
        4 => s.max,
        else => s.stddev,
    };
}

/// B 相对 A 的百分比变化。
fn pct(a: f64, b: f64) f64 {
    return (b - a) / a * 100.0;
}

fn numLen(value: f64) usize {
    var buf: [64]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, "{d:.2}", .{value}) catch return buf.len;
    return text.len;
}

fn deltaLen(a: f64, b: f64) usize {
    var buf: [64]u8 = undefined;
    const d = pct(a, b);
    const text = std.fmt.bufPrint(&buf, "{s}{d:.1}%", .{ if (d >= 0) "+" else "", d }) catch return buf.len;
    return text.len;
}

fn verdictText(buf: []u8, options: Options, delta: f64) []const u8 {
    if (@abs(delta) <= options.tie_percent) return "tie";
    const winner = if (delta < 0) options.b_label else options.a_label;
    return std.fmt.bufPrint(buf, "{s} {d:.1}% faster", .{ winner, @abs(delta) }) catch "?";
}
