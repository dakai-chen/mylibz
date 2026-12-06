const std = @import("std");
const Allocator = std.mem.Allocator;
const windows = std.os.windows;

const win32error = @import("win32error.zig");

extern "psapi" fn EnumProcesses(
    lpidProcess: [*]windows.DWORD,
    cb: windows.DWORD,
    lpcbNeeded: *windows.DWORD,
) callconv(.winapi) windows.BOOL;

/// 枚举系统进程 PID
///
/// 若系统进程数量多于 buf 容量，溢出部分将被丢弃
pub fn enumProcesses(buf: []windows.DWORD) ?[]windows.DWORD {
    const max_len = std.math.maxInt(windows.DWORD) / @sizeOf(windows.DWORD);
    const buf_len: windows.DWORD = if (buf.len > max_len) max_len else @intCast(buf.len);
    const buf_size = buf_len * @sizeOf(windows.DWORD);

    var out_size: windows.DWORD = undefined;
    if (EnumProcesses(buf.ptr, buf_size, &out_size) == .FALSE) {
        win32error.logCurrentWin32Error(@src());
        return null;
    }

    std.debug.assert(out_size <= buf_size);

    const len = out_size / @sizeOf(windows.DWORD);
    return buf[0..len];
}

pub const ProcessesSnapshot = struct {
    snapshot_handle: windows.HANDLE,
    first: bool,

    pub fn init() !ProcessesSnapshot {
        const handle = CreateToolhelp32Snapshot(flags.TH32CS_SNAPPROCESS, 0);
        if (handle == windows.INVALID_HANDLE_VALUE) {
            win32error.logCurrentWin32Error(@src());
            return error.CreateProcessesSnapshotFailed;
        }
        return .{ .snapshot_handle = handle, .first = true };
    }

    pub fn deinit(self: *const ProcessesSnapshot) void {
        windows.CloseHandle(self.snapshot_handle);
    }

    pub fn next(self: *ProcessesSnapshot, pe32: *PROCESSENTRY32) bool {
        if (self.first) {
            self.first = false;
            return Process32First(self.snapshot_handle, pe32) != .FALSE;
        } else {
            return Process32Next(self.snapshot_handle, pe32) != .FALSE;
        }
    }

    pub fn nextWide(self: *ProcessesSnapshot, pe32: *PROCESSENTRY32W) bool {
        if (self.first) {
            self.first = false;
            return Process32FirstW(self.snapshot_handle, pe32) != .FALSE;
        } else {
            return Process32NextW(self.snapshot_handle, pe32) != .FALSE;
        }
    }

    pub const PROCESSENTRY32 = extern struct {
        dwSize: windows.DWORD,
        cntUsage: windows.DWORD,
        th32ProcessID: windows.DWORD,
        th32DefaultHeapID: windows.ULONG_PTR,
        th32ModuleID: windows.DWORD,
        cntThreads: windows.DWORD,
        th32ParentProcessID: windows.DWORD,
        pcPriClassBase: windows.LONG,
        dwFlags: windows.DWORD,
        szExeFile: [windows.MAX_PATH]windows.CHAR,

        pub const init: PROCESSENTRY32 = blk: {
            var pe32: PROCESSENTRY32 = undefined;
            pe32.dwSize = @sizeOf(PROCESSENTRY32);
            break :blk pe32;
        };
    };

    pub const PROCESSENTRY32W = extern struct {
        dwSize: windows.DWORD,
        cntUsage: windows.DWORD,
        th32ProcessID: windows.DWORD,
        th32DefaultHeapID: windows.ULONG_PTR,
        th32ModuleID: windows.DWORD,
        cntThreads: windows.DWORD,
        th32ParentProcessID: windows.DWORD,
        pcPriClassBase: windows.LONG,
        dwFlags: windows.DWORD,
        szExeFile: [windows.MAX_PATH]windows.WCHAR,

        pub const init: PROCESSENTRY32W = blk: {
            var pe32: PROCESSENTRY32W = undefined;
            pe32.dwSize = @sizeOf(PROCESSENTRY32W);
            break :blk pe32;
        };
    };

    const flags = struct {
        /// 包括快照 th32ProcessID 中指定的进程的所有堆。 若要枚举堆，请参阅 Heap32ListFirst。
        pub const TH32CS_SNAPHEAPLIST: windows.DWORD = 0x00000001;
        /// 包括系统中快照中的所有进程。 若要枚举进程，请参阅 Process32First。
        pub const TH32CS_SNAPPROCESS: windows.DWORD = 0x00000002;
        /// 包括快照系统中的所有线程。 若要枚举线程，请参阅 Thread32First。
        /// 若要标识属于特定进程的线程，请在枚举线程时将其进程标识符与 THREADENTRY32 结构的 th32OwnerProcessID 成员进行比较。
        pub const TH32CS_SNAPTHREAD: windows.DWORD = 0x00000004;
        /// 包括快照 th32ProcessID 中指定的进程的所有模块。 若要枚举模块，请参阅 Module32First。 如果函数失败并 出现ERROR_BAD_LENGTH，请重试该函数，直到成功。
        /// 64 位 Windows： 在 32 位进程中使用此标志包括 th32ProcessID 中指定的进程的 32 位模块，而在 64 位进程中使用它包括 64 位模块。 若要从 64 位进程包括 th32ProcessID 中指定的进程的 32 位模块，请使用 TH32CS_SNAPMODULE32 标志。
        pub const TH32CS_SNAPMODULE: windows.DWORD = 0x00000008;
        /// 从 64 位进程调用时，包括快照中 th32ProcessID 中指定的进程的所有 32 位模块。 此标志可以与 TH32CS_SNAPMODULE 或 TH32CS_SNAPALL结合使用。 如果函数失败并 出现ERROR_BAD_LENGTH，请重试该函数，直到成功。
        pub const TH32CS_SNAPMODULE32: windows.DWORD = 0x00000010;
        /// 指示快照句柄是可继承的。
        pub const TH32CS_INHERIT: windows.DWORD = 0x80000000;
        /// 包括系统中的所有进程和线程，以及 th32ProcessID 中指定的进程的堆和模块。 等效于指定使用 OR 操作 (“|”组合的TH32CS_SNAPHEAPLIST、TH32CS_SNAPMODULE、TH32CS_SNAPPROCESS和TH32CS_SNAPTHREAD值) 。
        pub const TH32CS_SNAPALL: windows.DWORD = TH32CS_SNAPHEAPLIST | TH32CS_SNAPMODULE | TH32CS_SNAPPROCESS | TH32CS_SNAPTHREAD;
    };

    extern "kernel32" fn CreateToolhelp32Snapshot(dwFlags: windows.DWORD, th32ProcessID: windows.DWORD) callconv(.winapi) windows.HANDLE;
    extern "kernel32" fn Process32First(hSnapshot: windows.HANDLE, lppe: *PROCESSENTRY32) callconv(.winapi) windows.BOOL;
    extern "kernel32" fn Process32FirstW(hSnapshot: windows.HANDLE, lppe: *PROCESSENTRY32W) callconv(.winapi) windows.BOOL;
    extern "kernel32" fn Process32Next(hSnapshot: windows.HANDLE, lppe: *PROCESSENTRY32) callconv(.winapi) windows.BOOL;
    extern "kernel32" fn Process32NextW(hSnapshot: windows.HANDLE, lppe: *PROCESSENTRY32W) callconv(.winapi) windows.BOOL;
};

pub const Process = struct {
    handle: windows.HANDLE,

    pub fn open(pid: windows.DWORD, desired_access: windows.DWORD) !Process {
        const handle = OpenProcess(desired_access, .FALSE, pid) orelse {
            win32error.logCurrentWin32Error(@src());
            return error.OpenProcessFailed;
        };
        return .{ .handle = handle };
    }

    pub fn close(self: *const Process) void {
        windows.CloseHandle(self.handle);
    }

    pub fn queryMemoryRegionAt(self: *const Process, address: usize, mb_info: *MEMORY_BASIC_INFORMATION) !void {
        if (VirtualQueryEx(self.handle, @ptrFromInt(address), mb_info, @sizeOf(MEMORY_BASIC_INFORMATION)) == 0) {
            win32error.logCurrentWin32Error(@src());
            return error.VirtualQueryFailed;
        }
    }

    pub fn typedReadMemory(self: *const Process, address: usize, comptime T: type) ?T {
        var value: T = undefined;
        const buf = self.readMemory(address, @ptrCast(&value)) orelse return null;
        if (buf.len != @sizeOf(T)) return null;
        return value;
    }

    pub fn typedWriteMemory(self: *const Process, address: usize, comptime T: type, value: T) usize {
        return self.writeMemory(address, @ptrCast(&value));
    }

    pub fn readMemory(self: *const Process, address: usize, buf: []u8) ?[]u8 {
        var bytes: usize = undefined;
        if (ReadProcessMemory(self.handle, @ptrFromInt(address), buf.ptr, buf.len, &bytes) == .FALSE) {
            win32error.logCurrentWin32Error(@src());
            return null;
        }
        return buf[0..bytes];
    }

    pub fn writeMemory(self: *const Process, address: usize, buf: []const u8) usize {
        var bytes: usize = undefined;
        if (WriteProcessMemory(self.handle, @ptrFromInt(address), buf.ptr, buf.len, &bytes) == .FALSE) {
            win32error.logCurrentWin32Error(@src());
            return 0;
        }
        return bytes;
    }

    pub fn alignScanMemoryForValue(self: *const Process, allocator: Allocator, comptime T: type, value: T) ![]usize {
        var cursor: usize = 0;
        var mbi: Process.MEMORY_BASIC_INFORMATION = undefined;

        const buffer = try allocator.alignedAlloc(u8, .of(T), 64 * 1024);
        defer allocator.free(buffer);

        var results: std.ArrayList(usize) = .empty;
        defer results.deinit(allocator);

        while (true) {
            self.queryMemoryRegionAt(cursor, &mbi) catch break;
            cursor = @intFromPtr(mbi.BaseAddress);
            const region_end = cursor + mbi.RegionSize;
            defer cursor = region_end;

            if (mbi.State == .MEM_COMMIT) while (true) {
                cursor = std.mem.Alignment.of(T).forward(cursor);
                if (cursor >= region_end) break;

                const len = @min(region_end - cursor, buffer.len);
                if (len < @sizeOf(T)) break;
                const buffered = self.readMemory(cursor, buffer[0..len]) orelse break;

                if (@alignOf(T) == @sizeOf(T) and @typeInfo(T) == .int) {
                    const elem_count = buffered.len / @sizeOf(T);
                    const elem_slice = @as([*]T, @ptrCast(@alignCast(buffered.ptr)))[0..elem_count];

                    var pos: usize = 0;
                    while (std.mem.findScalarPos(T, elem_slice, pos, value)) |i| : (pos = i + 1) {
                        try results.append(allocator, cursor + i * @sizeOf(T));
                    }
                    cursor += elem_count * @sizeOf(T);
                } else {
                    var offset: usize = 0;
                    while ((offset + @sizeOf(T)) <= buffered.len) : (offset += @alignOf(T)) {
                        const p: *const T = @ptrCast(@alignCast(buffered.ptr + offset));
                        if (std.meta.eql(value, p.*)) {
                            try results.append(allocator, cursor + offset);
                        }
                    }
                    cursor += offset;
                }
            };
        }
        return results.toOwnedSlice(allocator);
    }

    pub const access = struct {
        /// TerminateProcess 结束进程
        pub const PROCESS_TERMINATE: windows.DWORD = 0x0001;
        /// CreateRemoteThread 远程创建线程（注入）
        pub const PROCESS_CREATE_THREAD: windows.DWORD = 0x0002;
        /// VirtualAllocEx / VirtualProtectEx，分配、修改内存保护
        pub const PROCESS_VM_OPERATION: windows.DWORD = 0x0008;
        /// ReadProcessMemory 读内存【扫描必备】
        pub const PROCESS_VM_READ: windows.DWORD = 0x0010;
        /// WriteProcessMemory 写内存【CE 冻结、注入写】
        pub const PROCESS_VM_WRITE: windows.DWORD = 0x0020;
        /// DuplicateHandle 复制句柄
        pub const PROCESS_DUP_HANDLE: windows.DWORD = 0x0040;
        /// 用作子进程父进程（很少用）
        pub const PROCESS_CREATE_PROCESS: windows.DWORD = 0x0080;
        /// 设置进程内存配额
        pub const PROCESS_SET_QUOTA: windows.DWORD = 0x0100;
        /// SetPriorityClass、设置进程信息
        pub const PROCESS_SET_INFORMATION: windows.DWORD = 0x0200;
        /// VirtualQueryEx、GetExitCodeProcess、GetPriorityClass【扫描必备】
        pub const PROCESS_QUERY_INFORMATION: windows.DWORD = 0x0400;
        /// SuspendProcess / ResumeProcess 挂起恢复进程
        pub const PROCESS_SUSPEND_RESUME: windows.DWORD = 0x0800;
        /// 有限查询（低权限也能拿少量信息，比上面宽松）
        pub const PROCESS_QUERY_LIMITED_INFORMATION: windows.DWORD = 0x1000;
        /// 全部权限（不推荐，容易被反作弊拦截）
        pub const PROCESS_ALL_ACCESS: windows.DWORD = 0x001F0FFF;
        /// WaitForSingleObject 等待进程退出
        pub const SYNCHRONIZE: windows.DWORD = 0x00100000;
    };

    pub const MEMORY_BASIC_INFORMATION = extern struct {
        BaseAddress: windows.PVOID,
        AllocationBase: windows.PVOID,
        AllocationProtect: windows.DWORD,
        PartitionId: windows.WORD,
        RegionSize: windows.SIZE_T,
        State: MemoryState,
        Protect: windows.DWORD,
        Type: MemoryType,
    };

    pub const MemoryState = enum(windows.DWORD) {
        /// 指示已为其分配物理存储的已提交页，无论是在内存中还是在磁盘上的分页文件中。
        MEM_COMMIT = 0x1000,
        /// 指示调用进程无法访问且可供分配的免费页面。 对于免费页面， AllocationBase、 AllocationProtect、 Protect 和 Type 成员中的信息未定义。
        MEM_FREE = 0x10000,
        /// 指示保留页，其中保留进程的虚拟地址空间范围而不分配任何物理存储。 对于保留页， “保护 ”成员中的信息未定义。
        MEM_RESERVE = 0x2000,
    };

    pub const MemoryType = enum(windows.DWORD) {
        /// 指示区域中的内存页映射到图像节的视图中。
        MEM_IMAGE = 0x1000000,
        /// 指示区域中的内存页映射到节的视图中。
        MEM_MAPPED = 0x40000,
        /// 指示区域中的内存页是专用 (，而不是由其他进程) 共享。
        MEM_PRIVATE = 0x20000,
        /// 其他值
        _,
    };

    extern "kernel32" fn OpenProcess(dwDesiredAccess: windows.DWORD, bInheritHandle: windows.BOOL, dwProcessId: windows.DWORD) callconv(.winapi) ?windows.HANDLE;
    extern "kernel32" fn VirtualQueryEx(hProcess: windows.HANDLE, lpAddress: ?windows.LPCVOID, lpBuffer: *MEMORY_BASIC_INFORMATION, dwLength: windows.SIZE_T) callconv(.winapi) windows.SIZE_T;
    extern "kernel32" fn ReadProcessMemory(hProcess: windows.HANDLE, lpBaseAddress: windows.LPCVOID, lpBuffer: windows.LPVOID, nSize: windows.SIZE_T, lpNumberOfBytesRead: *windows.SIZE_T) callconv(.winapi) windows.BOOL;
    extern "kernel32" fn WriteProcessMemory(hProcess: windows.HANDLE, lpBaseAddress: windows.LPVOID, lpBuffer: windows.LPCVOID, nSize: windows.SIZE_T, lpNumberOfBytesWritten: *windows.SIZE_T) callconv(.winapi) windows.BOOL;
};
