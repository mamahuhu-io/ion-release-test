//! Owns a ConPTY, child job/process, reader, bounded writer and shutdown.
const Session = @This();
const std = @import("std");
const host_io = @import("io.zig");
const win = std.os.windows;
const api = @import("../os/windows.zig");
const Launch = @import("../os/windows/launch_status.zig");
const Process = @import("../os/windows/process.zig");
const Pty = @import("../pty.zig").Pty;
const allocator = std.heap.page_allocator;
const jobs = struct {
    extern "kernel32" fn CreateEventW(?*const win.SECURITY_ATTRIBUTES, win.BOOL, win.BOOL, ?[*:0]const u16) callconv(.winapi) ?win.HANDLE;
    extern "kernel32" fn ResetEvent(win.HANDLE) callconv(.winapi) win.BOOL;
    extern "kernel32" fn CreateJobObjectW(?*const win.SECURITY_ATTRIBUTES, ?[*:0]const u16) callconv(.winapi) ?win.HANDLE;
    extern "kernel32" fn SetInformationJobObject(win.HANDLE, u32, *const anyopaque, u32) callconv(.winapi) win.BOOL;
    extern "kernel32" fn TerminateJobObject(win.HANDLE, u32) callconv(.winapi) win.BOOL;
    extern "kernel32" fn IsProcessInJob(win.HANDLE, win.HANDLE, *win.BOOL) callconv(.winapi) win.BOOL;
    const Basic = extern struct { process_time: i64 = 0, job_time: i64 = 0, flags: u32 = 0x2000, min_ws: usize = 0, max_ws: usize = 0, active: u32 = 0, affinity: usize = 0, priority: u32 = 0, scheduling: u32 = 0 };
    const Limits = extern struct { basic: Basic = .{}, io: [6]u64 = @splat(0), process_memory: usize = 0, job_memory: usize = 0, peak_process: usize = 0, peak_job: usize = 0 };
};
pty: Pty,
process: win.HANDLE,
job: win.HANDLE,
userdata: *anyopaque,
output: *const fn (*anyopaque, []const u8) void,
reader: ?std.Thread = null,
writer: ?std.Thread = null,
closing: std.atomic.Value(bool) = .init(false),
stop_reader: std.atomic.Value(bool) = .init(false),
reader_done: std.atomic.Value(bool) = .init(false),
io_error: std.atomic.Value(u32) = .init(0),
queue_mutex: std.Io.Mutex = .init,
queue_condition: std.Io.Condition = .init,
queue: [65536]u8 = undefined,
head: usize = 0,
length: usize = 0,

pub fn create(options: Process.Options, cols: u16, rows: u16, userdata: *anyopaque, output: *const fn (*anyopaque, []const u8) void) !*Session {
    const job = jobs.CreateJobObjectW(null, null) orelse return error.JobFailed;
    errdefer win.CloseHandle(job);
    const limits: jobs.Limits = .{};
    if (jobs.SetInformationJobObject(job, 9, &limits, @sizeOf(jobs.Limits)) == api.FALSE) return error.JobFailed;
    var pty = try Pty.open(.{ .ws_col = cols, .ws_row = rows });
    errdefer pty.deinit();
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    var opts = options;
    const host_dir = try std.process.executableDirPathAlloc(host_io.get(), arena.allocator());
    const launcher = try std.fs.path.join(arena.allocator(), &.{ host_dir, "ion-session-launcher.exe" });
    var nonce: [16]u8 = undefined;
    try std.Io.randomSecure(host_io.get(), &nonce);
    const name = try std.fmt.allocPrint(arena.allocator(), "Local\\Ion-launch-{s}", .{std.fmt.bytesToHex(nonce, .lower)});
    const wide_name = try std.unicode.utf8ToUtf16LeAllocZ(arena.allocator(), name);
    const status = try Launch.Status.open(wide_name, true);
    defer status.deinit();
    const argv = try arena.allocator().alloc([]const u8, options.args.len + 2);
    argv[0] = launcher;
    argv[1] = name;
    @memcpy(argv[2..], options.args);
    opts.path = launcher;
    opts.args = argv;
    opts.pseudo_console = pty.pseudo_console;
    opts.job = job;
    const process = try Process.start(arena.allocator(), opts);
    errdefer {
        _ = jobs.TerminateJobObject(job, 1);
        win.CloseHandle(process);
    }
    var waited: usize = 0;
    while (status.get() == Launch.pending) : (waited += 5) {
        if (waited >= 10000) return error.ChildStartFailed;
        if ((try Process.poll(process, 0)) != null and status.get() == Launch.pending) return error.ChildStartFailed;
        std.Io.sleep(host_io.get(), .fromMilliseconds(5), .awake) catch unreachable;
    }
    if (status.get() != 0) return error.ChildStartFailed;
    // ConPTY owns duplicates; releasing these ends makes EOF observable.
    pty.releaseChildEnds();
    const self = try allocator.create(Session);
    self.* = .{ .pty = pty, .process = process, .job = job, .userdata = userdata, .output = output };
    return self;
}
pub fn startThreads(self: *Session) !void {
    self.writer = try std.Thread.spawn(.{}, writeLoop, .{self});
    self.reader = try std.Thread.spawn(.{}, readLoop, .{self});
}
pub fn send(self: *Session, bytes: []const u8) !void {
    self.queue_mutex.lockUncancelable(host_io.get());
    defer self.queue_mutex.unlock(host_io.get());
    if (self.closing.load(.acquire)) return error.Closing;
    if (self.io_error.load(.acquire) != 0) return error.IoFailed;
    if (bytes.len > self.queue.len - self.length) return error.Backpressure;
    for (bytes, 0..) |byte, i| self.queue[(self.head + self.length + i) % self.queue.len] = byte;
    self.length += bytes.len;
    self.queue_condition.signal(host_io.get());
}
pub fn resize(self: *Session, cols: u16, rows: u16) !void {
    try self.pty.setSize(.{ .ws_col = cols, .ws_row = rows });
}
// The caller holds the surface lock, so the job cannot close during this check.
pub fn containsProcess(self: *Session, process: win.HANDLE) !bool {
    var member: win.BOOL = api.FALSE;
    if (jobs.IsProcessInJob(process, self.job, &member) == api.FALSE) return error.JobFailed;
    return member != api.FALSE;
}
pub fn poll(self: *Session) !?u32 {
    return Process.poll(self.process, 0);
}

fn readLoop(self: *Session) void {
    defer self.reader_done.store(true, .release);
    var buffer: [8192]u8 = undefined;
    while (!self.stop_reader.load(.acquire)) {
        var available: u32 = 0;
        if (api.exp.kernel32.PeekNamedPipe(self.pty.out_pipe, null, 0, null, &available, null) == api.FALSE) {
            const code = @intFromEnum(api.GetLastError());
            if (code != 109 and !self.closing.load(.acquire)) self.io_error.store(code, .release);
            return;
        }
        if (available == 0) {
            std.Io.sleep(host_io.get(), .fromMilliseconds(5), .awake) catch unreachable;
            continue;
        }
        var count: u32 = 0;
        if (api.exp.kernel32.ReadFile(self.pty.out_pipe, &buffer, @min(available, buffer.len), &count, null) == api.FALSE) {
            if (!self.closing.load(.acquire)) self.io_error.store(@intFromEnum(api.GetLastError()), .release);
            return;
        }
        if (count == 0) return;
        // Keep draining during ClosePseudoConsole, but stop mutating state.
        if (!self.closing.load(.acquire)) self.output(self.userdata, buffer[0..count]);
    }
}
fn writeLoop(self: *Session) void {
    const event = jobs.CreateEventW(null, api.TRUE, api.FALSE, null) orelse {
        self.io_error.store(8, .release);
        return;
    };
    defer win.CloseHandle(event);
    var buffer: [4096]u8 = undefined;
    while (true) {
        self.queue_mutex.lockUncancelable(host_io.get());
        while (self.length == 0 and !self.closing.load(.acquire)) self.queue_condition.waitUncancelable(host_io.get(), &self.queue_mutex);
        if (self.closing.load(.acquire)) {
            self.queue_mutex.unlock(host_io.get());
            return;
        }
        const count = @min(self.length, buffer.len);
        for (buffer[0..count], 0..) |*byte, i| byte.* = self.queue[(self.head + i) % self.queue.len];
        self.head = (self.head + count) % self.queue.len;
        self.length -= count;
        self.queue_mutex.unlock(host_io.get());
        var offset: usize = 0;
        while (offset < count) {
            var overlapped: api.OVERLAPPED = std.mem.zeroes(api.OVERLAPPED);
            overlapped.hEvent = event;
            _ = jobs.ResetEvent(event);
            var written: u32 = 0;
            if (api.exp.kernel32.WriteFile(self.pty.in_pipe, buffer[offset..].ptr, @intCast(count - offset), &written, &overlapped) == api.FALSE) {
                if (api.GetLastError() != .IO_PENDING) {
                    self.io_error.store(@intFromEnum(api.GetLastError()), .release);
                    return;
                }
                while (api.exp.kernel32.WaitForSingleObject(event, 50) == 258) {
                    if (self.closing.load(.acquire)) {
                        _ = api.exp.kernel32.CancelIoEx(self.pty.in_pipe, &overlapped);
                        _ = api.exp.kernel32.GetOverlappedResult(self.pty.in_pipe, &overlapped, &written, api.TRUE);
                        return;
                    }
                }
                if (api.exp.kernel32.GetOverlappedResult(self.pty.in_pipe, &overlapped, &written, api.FALSE) == api.FALSE) {
                    if (!self.closing.load(.acquire)) self.io_error.store(@intFromEnum(api.GetLastError()), .release);
                    return;
                }
            }
            if (written == 0) {
                self.io_error.store(109, .release);
                return;
            }
            offset += written;
        }
    }
}
pub fn destroy(self: *Session) void {
    self.queue_mutex.lockUncancelable(host_io.get());
    self.closing.store(true, .release);
    self.queue_condition.broadcast(host_io.get());
    self.queue_mutex.unlock(host_io.get());
    if (self.writer) |thread| thread.join();
    // Kills the whole child tree; never wait for a live, blocked shell.
    _ = jobs.TerminateJobObject(self.job, 1);
    _ = Process.poll(self.process, 2000) catch null;
    // Reader remains active and drains until pseudoconsole shutdown completes.
    self.pty.closeConsole();
    var elapsed: usize = 0;
    while (self.reader != null and !self.reader_done.load(.acquire) and elapsed < 2000) : (elapsed += 5) std.Io.sleep(host_io.get(), .fromMilliseconds(5), .awake) catch unreachable;
    self.stop_reader.store(true, .release);
    if (self.reader) |thread| thread.join();
    self.pty.deinit();
    win.CloseHandle(self.process);
    win.CloseHandle(self.job);
    allocator.destroy(self);
}
