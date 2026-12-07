//! Child-side console setup. SSH/CI parents may inherit CTRL+C ignore state.
//! Keep the launcher alive while child shells handle CTRL+C themselves.
const std = @import("std");
const win = std.os.windows;
const api = @import("os/windows.zig");
const Launch = @import("os/windows/launch_status.zig");
const Process = @import("os/windows/process.zig");
extern "kernel32" fn SetConsoleCtrlHandler(?*const fn (u32) callconv(.winapi) win.BOOL, win.BOOL) callconv(.winapi) win.BOOL;
fn control(event: u32) callconv(.winapi) win.BOOL {
    return if (event == 0 or event == 1) api.TRUE else api.FALSE;
}
pub fn main(init: std.process.Init.Minimal) !void {
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const args = try init.args.toSlice(a);
    if (args.len < 3) return error.MissingExecutable;
    const name = try std.unicode.utf8ToUtf16LeAllocZ(a, args[1]);
    const status = try Launch.Status.open(name, false);
    defer status.deinit();
    errdefer status.set(1);
    if (SetConsoleCtrlHandler(null, api.FALSE) == api.FALSE) return error.ConsoleControlFailed;
    if (SetConsoleCtrlHandler(control, api.TRUE) == api.FALSE) return error.ConsoleControlFailed;
    const process = try Process.start(a, .{ .path = args[2], .args = args[2..], .stdin = std.Io.File.stdin(), .stdout = std.Io.File.stdout(), .stderr = std.Io.File.stderr() });
    status.set(0);
    const code = (try Process.poll(process, api.INFINITE)).?;
    win.CloseHandle(process);
    api.exp.kernel32.ExitProcess(code);
}
