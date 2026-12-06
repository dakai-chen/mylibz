const std = @import("std");
const Io = std.Io;
const Timeout = std.Io.Timeout;

fn FunctionReturnType(function: anytype) type {
    return @typeInfo(@TypeOf(function)).@"fn".return_type.?;
}

pub fn awaitTimeout(
    io: Io,
    timeout: Timeout,
    function: anytype,
    args: std.meta.ArgsTuple(@TypeOf(function)),
) error{ConcurrencyUnavailable}!FunctionReturnType(function) {
    const FnReturnType = FunctionReturnType(function);
    const SelectBranch = union(enum) {
        timeout: Io.Cancelable!void,
        completed: FnReturnType,
    };

    var outcome: FnReturnType = undefined;
    {
        var select_buffer: [2]SelectBranch = undefined;
        var select: Io.Select(SelectBranch) = .init(io, &select_buffer);
        defer while (select.cancel()) |branch| switch (branch) {
            .timeout => {},
            .completed => |value| outcome = value,
        };

        try select.concurrent(.timeout, Timeout.sleep, .{ timeout, io });
        try select.concurrent(.completed, function, args);

        // 任务已提交启动，后续禁止抛出错误
        // 确保业务结果经 outcome 回传给调用方，否则可能导致资源泄漏
        errdefer comptime unreachable;

        if (select.await()) |branch| switch (branch) {
            .timeout => {},
            .completed => |value| outcome = value,
        } else |_| {}
    }
    return outcome;
}
