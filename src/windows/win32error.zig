const std = @import("std");
const windows = std.os.windows;

pub fn logCurrentWin32Error(src: std.lang.SourceLocation) void {
    std.log.debug("{s}:{}:{} [{s}] win32 error code: {}", .{
        src.file,
        src.line,
        src.column,
        src.fn_name,
        windows.GetLastError(),
    });
}
