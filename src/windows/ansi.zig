const std = @import("std");
const Allocator = std.mem.Allocator;
const windows = std.os.windows;

pub fn fromUtf8(allocator: Allocator, utf8: []const u8) error{ OutOfMemory, InvalidUtf8, NoUnicodeTranslation }![:0]u8 {
    const utf16 = try std.unicode.utf8ToUtf16LeAllocZ(allocator, utf8);
    defer allocator.free(utf16);
    return fromUtf16(allocator, utf16);
}

pub fn fromUtf16(allocator: Allocator, utf16: [*:0]const u16) error{ OutOfMemory, NoUnicodeTranslation }![:0]u8 {
    const code_page = GetACP();
    const need_bytes = WideCharToMultiByte(code_page, 0, utf16, -1, null, 0, null, null);

    if (need_bytes == 0) switch (windows.GetLastError()) {
        .NO_UNICODE_TRANSLATION => return error.NoUnicodeTranslation,
        else => unreachable,
    };

    const ansi_len = std.math.cast(usize, need_bytes) orelse return error.OutOfMemory;
    const ansi = try allocator.alloc(u8, ansi_len);
    errdefer allocator.free(ansi);

    if (WideCharToMultiByte(code_page, 0, utf16, -1, ansi.ptr, @intCast(ansi.len), null, null) == 0) switch (windows.GetLastError()) {
        .NO_UNICODE_TRANSLATION => return error.NoUnicodeTranslation,
        else => unreachable,
    };
    return ansi[0..(ansi.len - 1) :0];
}

extern "kernel32" fn GetACP() callconv(.winapi) windows.UINT;
extern "kernel32" fn WideCharToMultiByte(
    CodePage: windows.UINT,
    dwFlags: windows.DWORD,
    lpWideCharStr: [*]const windows.WCHAR,
    cchWideChar: c_int,
    lpMultiByteStr: ?[*]windows.CHAR,
    cbMultiByte: c_int,
    lpDefaultChar: ?[*:0]const windows.CHAR,
    lpUsedDefaultChar: ?*windows.BOOL,
) callconv(.winapi) c_int;
