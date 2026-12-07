//! Console-side oracle: uses Windows console APIs, not the host's reported size.
const std = @import("std");
const win = std.os.windows;
extern "kernel32" fn SetConsoleCP(u32) callconv(.winapi) win.BOOL;
extern "kernel32" fn GetProcessId(win.HANDLE) callconv(.winapi) u32;
fn output(comptime fmt: []const u8, args: anytype) !void {
    var buf: [8192]u8 = undefined;
    const text = try std.fmt.bufPrint(&buf, fmt, args);
    try std.fs.File.stdout().writeAll(text);
}
pub fn main() !void {
    const a = std.heap.page_allocator;
    const args = try std.process.argsAlloc(a);
    defer std.process.argsFree(a, args);
    _ = win.kernel32.SetConsoleOutputCP(65001);
    _ = SetConsoleCP(65001);
    if (args.len < 2) return error.MissingMode;
    if (std.mem.eql(u8, args[1], "argv")) {
        for (args[2..]) |arg| try output("[{d}:{s}]\r\n", .{ arg.len, arg });
        const cwd = try std.process.getCwdAlloc(a);
        defer a.free(cwd);
        const env = try std.process.getEnvVarOwned(a, "ION_W1C_TEST");
        defer a.free(env);
        try output("CWD:{s}\r\nENV:{s}\r\nARGV_DONE\r\n", .{ cwd, env });
        std.process.exit(37);
    } else if (std.mem.eql(u8, args[1], "delay259")) {
        std.Thread.sleep(500 * std.time.ns_per_ms);
        win.kernel32.ExitProcess(259);
    } else if (std.mem.eql(u8, args[1], "size")) {
        while (true) {
            var info: win.CONSOLE_SCREEN_BUFFER_INFO = undefined;
            if (win.kernel32.GetConsoleScreenBufferInfo(std.fs.File.stdout().handle, &info) == 0) return error.ConsoleSizeFailed;
            try output("SIZE:{d}x{d}\r\n", .{ info.srWindow.Right - info.srWindow.Left + 1, info.srWindow.Bottom - info.srWindow.Top + 1 });
            var buf: [128]u8 = undefined;
            const count = try std.fs.File.stdin().read(&buf);
            if (count == 0 or std.mem.indexOfScalar(u8, buf[0..count], 'q') != null) return;
        }
    } else if (std.mem.eql(u8, args[1], "soak")) {
        var i: u64 = 0;
        while (true) : (i += 1) {
            try output("SOAK {d} 中文 宽字符 😀 0123456789\r\n", .{i});
            std.Thread.sleep(10 * std.time.ns_per_ms);
        }
    } else if (std.mem.eql(u8, args[1], "flood")) {
        const cmd = try std.process.getEnvVarOwned(a, "ComSpec");
        defer a.free(cmd);
        var child = std.process.Child.init(&.{ cmd, "/D", "/C", "ping -n 60 127.0.0.1 >nul" }, a);
        try child.spawn();
        const id = GetProcessId(child.id);
        try output("CHILD_PID:{d}\r\n", .{id});
        std.Thread.sleep(100 * std.time.ns_per_ms);
        while (true) try output("flood 0123456789012345678901234567890123456789\r\n", .{});
    }
}
