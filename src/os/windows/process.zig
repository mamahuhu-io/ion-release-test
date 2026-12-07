//! Shared Windows process creation, argv quoting and nonblocking observation.
//! The caller owns the returned process handle. No terminal/UI dependencies.
const std = @import("std");
const windows = @import("../windows.zig");
const Allocator = std.mem.Allocator;
const mem = std.mem;
const EnvMap = std.process.Environ.Map;
extern "kernel32" fn AssignProcessToJobObject(windows.HANDLE, windows.HANDLE) callconv(.winapi) std.os.windows.BOOL;
extern "kernel32" fn ResumeThread(windows.HANDLE) callconv(.winapi) windows.DWORD;
pub const Options = struct {
    path: []const u8,
    args: []const []const u8,
    cwd: ?[]const u8 = null,
    env: ?*const EnvMap = null,
    pseudo_console: ?windows.HPCON = null,
    job: ?windows.HANDLE = null,
    stdin: ?std.Io.File = null,
    stdout: ?std.Io.File = null,
    stderr: ?std.Io.File = null,
};
pub fn start(arena: Allocator, options: Options) !windows.HANDLE {
    if (options.path.len == 0 or mem.indexOfScalar(u8, options.path, 0) != null) return error.InvalidArgument;
    if (options.cwd) |cwd| if (mem.indexOfScalar(u8, cwd, 0) != null) return error.InvalidArgument;

    const application_w = try std.unicode.utf8ToUtf16LeAllocZ(arena, options.path);
    const cwd_w = if (options.cwd) |cwd| try std.unicode.utf8ToUtf16LeAllocZ(arena, cwd) else null;
    const command_line_w = if (options.args.len > 0) b: {
        const command_line = try commandLine(arena, options.args);
        break :b try std.unicode.utf8ToUtf16LeAllocZ(arena, command_line);
    } else null;
    const env_w = if (options.env) |env_map| try createWindowsEnvBlock(arena, env_map) else null;

    const any_null_fd = options.pseudo_console == null and (options.stdin == null or options.stdout == null or options.stderr == null);
    const null_fd = if (any_null_fd) handle: {
        const handle = windows.exp.kernel32.CreateFileW(
            std.unicode.utf8ToUtf16LeStringLiteral("NUL"),
            windows.GENERIC_READ | windows.GENERIC_WRITE,
            windows.FILE_SHARE_READ,
            null,
            windows.OPEN_EXISTING,
            windows.FILE_ATTRIBUTE_NORMAL,
            null,
        );
        if (handle == windows.INVALID_HANDLE_VALUE) return windows.unexpectedError(windows.GetLastError());
        break :handle handle;
    } else null;
    defer if (null_fd) |fd| std.os.windows.CloseHandle(fd);

    // TODO: In the case of having FDs instead of pty, need to set up
    // attributes such that the child process only inherits these handles,
    // then set bInheritsHandles below.

    const attribute_list, const stdin, const stdout, const stderr = if (options.pseudo_console) |pseudo_console| b: {
        var attribute_list_size: usize = undefined;
        _ = windows.exp.kernel32.InitializeProcThreadAttributeList(
            null,
            1,
            0,
            &attribute_list_size,
        );

        const attribute_list_buf = try arena.alignedAlloc(u8, .@"8", attribute_list_size);
        if (windows.exp.kernel32.InitializeProcThreadAttributeList(
            attribute_list_buf.ptr,
            1,
            0,
            &attribute_list_size,
        ) == windows.FALSE) return windows.unexpectedError(windows.GetLastError());

        errdefer windows.exp.kernel32.DeleteProcThreadAttributeList(attribute_list_buf.ptr);

        if (windows.exp.kernel32.UpdateProcThreadAttribute(
            attribute_list_buf.ptr,
            0,
            windows.PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE,
            pseudo_console,
            @sizeOf(windows.HPCON),
            null,
            null,
        ) == windows.FALSE) return windows.unexpectedError(windows.GetLastError());

        break :b .{ attribute_list_buf.ptr, null, null, null };
    } else b: {
        const stdin = if (options.stdin) |f| f.handle else null_fd.?;
        const stdout = if (options.stdout) |f| f.handle else null_fd.?;
        const stderr = if (options.stderr) |f| f.handle else null_fd.?;
        break :b .{ null, stdin, stdout, stderr };
    };

    defer if (attribute_list) |list| windows.exp.kernel32.DeleteProcThreadAttributeList(list);

    var startup_info_ex = windows.STARTUPINFOEX{
        .StartupInfo = .{
            .cb = if (attribute_list != null) @sizeOf(windows.STARTUPINFOEX) else @sizeOf(windows.STARTUPINFOW),
            .hStdError = stderr,
            .hStdOutput = stdout,
            .hStdInput = stdin,
            // Explicit NULL std handles force ConPTY defaults even when the host
            // itself was launched with redirected SSH/CI standard handles.
            .dwFlags = windows.STARTF_USESTDHANDLES,
            .lpReserved = null,
            .lpDesktop = null,
            .lpTitle = null,
            .dwX = 0,
            .dwY = 0,
            .dwXSize = 0,
            .dwYSize = 0,
            .dwXCountChars = 0,
            .dwYCountChars = 0,
            .dwFillAttribute = 0,
            .wShowWindow = 0,
            .cbReserved2 = 0,
            .lpReserved2 = null,
        },
        .lpAttributeList = attribute_list,
    };

    var flags: windows.DWORD = windows.CREATE_UNICODE_ENVIRONMENT;
    if (options.job != null) flags |= 0x00000004; // CREATE_SUSPENDED: assign job before any child code runs.
    if (attribute_list != null) flags |= windows.EXTENDED_STARTUPINFO_PRESENT;

    var process_information: windows.PROCESS_INFORMATION = undefined;
    if (windows.exp.kernel32.CreateProcessW(
        application_w.ptr,
        if (command_line_w) |w| w.ptr else null,
        null,
        null,
        if (options.pseudo_console == null) windows.TRUE else windows.FALSE,
        flags,
        if (env_w) |w| w.ptr else null,
        if (cwd_w) |w| w.ptr else null,
        @ptrCast(&startup_info_ex.StartupInfo),
        &process_information,
    ) == windows.FALSE) return windows.unexpectedError(windows.GetLastError());

    defer std.os.windows.CloseHandle(process_information.hThread);
    errdefer {
        _ = windows.exp.kernel32.TerminateProcess(process_information.hProcess, 1);
        std.os.windows.CloseHandle(process_information.hProcess);
    }
    if (options.job) |job| {
        if (AssignProcessToJobObject(job, process_information.hProcess) == windows.FALSE or ResumeThread(process_information.hThread) == 0xffffffff)
            return windows.unexpectedError(windows.GetLastError());
    }
    return process_information.hProcess;
}

fn createWindowsEnvBlock(allocator: mem.Allocator, env_map: *const EnvMap) ![]u16 {
    // count bytes needed
    const max_chars_needed = x: {
        var max_chars_needed: usize = 4; // 4 for the final 4 null bytes
        var it = env_map.iterator();
        while (it.next()) |pair| {
            // +1 for '='
            // +1 for null byte
            max_chars_needed += pair.key_ptr.len + pair.value_ptr.len + 2;
        }
        break :x max_chars_needed;
    };
    const result = try allocator.alloc(u16, max_chars_needed);
    errdefer allocator.free(result);

    var it = env_map.iterator();
    var i: usize = 0;
    while (it.next()) |pair| {
        i += try std.unicode.utf8ToUtf16Le(result[i..], pair.key_ptr.*);
        result[i] = '=';
        i += 1;
        i += try std.unicode.utf8ToUtf16Le(result[i..], pair.value_ptr.*);
        result[i] = 0;
        i += 1;
    }
    result[i] = 0;
    i += 1;
    result[i] = 0;
    i += 1;
    result[i] = 0;
    i += 1;
    result[i] = 0;
    i += 1;
    return try allocator.realloc(result, i);
}

/// Copied from Zig. This function could be made public in child_process.zig instead.
pub fn commandLine(allocator: mem.Allocator, argv: []const []const u8) ![:0]u8 {
    var buf: std.Io.Writer.Allocating = .init(allocator);
    defer buf.deinit();
    const writer = &buf.writer;

    for (argv, 0..) |arg, arg_i| {
        if (mem.indexOfScalar(u8, arg, 0) != null) return error.InvalidArgument;
        if (arg_i != 0) try writer.writeByte(' ');
        if (arg.len > 0 and mem.indexOfAny(u8, arg, " \t\n\"") == null) {
            try writer.writeAll(arg);
            continue;
        }
        try writer.writeByte('"');
        var backslash_count: usize = 0;
        for (arg) |byte| {
            switch (byte) {
                '\\' => backslash_count += 1,
                '"' => {
                    try writer.splatByteAll('\\', backslash_count * 2 + 1);
                    try writer.writeByte('"');
                    backslash_count = 0;
                },
                else => {
                    try writer.splatByteAll('\\', backslash_count);
                    try writer.writeByte(byte);
                    backslash_count = 0;
                },
            }
        }
        try writer.splatByteAll('\\', backslash_count * 2);
        try writer.writeByte('"');
    }

    return buf.toOwnedSliceSentinel(0);
}

/// null means still running. Exit code 259 is a valid result after signalled.
pub fn poll(handle: windows.HANDLE, timeout_ms: u32) !?u32 {
    const result = windows.exp.kernel32.WaitForSingleObject(handle, timeout_ms);
    if (result == 258) return null;
    if (result != 0) return windows.unexpectedError(windows.GetLastError());
    var code: u32 = undefined;
    if (windows.exp.kernel32.GetExitCodeProcess(handle, &code) == windows.FALSE)
        return windows.unexpectedError(windows.GetLastError());
    return code;
}
test "Windows argv empty quotes and trailing slash" {
    const a = std.testing.allocator;
    const line = try commandLine(a, &.{ "app.exe", "", "a b", "quote\"x", "C:\\space dir\\", "中文" });
    defer a.free(line);
    try std.testing.expectEqualStrings("app.exe \"\" \"a b\" \"quote\\\"x\" \"C:\\space dir\\\\\" 中文", line);
    try std.testing.expectError(error.InvalidArgument, commandLine(a, &.{ "app", "a\x00b" }));
}
