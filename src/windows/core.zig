//! Windows terminal state and local session boundary. No GPU or Apple ABI.
//! Calls are serialized; handles are never pointers and are not reused.
const std = @import("std");
const host_io = @import("io.zig");
const vt = @import("../lib_vt.zig");
const alloc = if (@import("builtin").is_test) std.testing.allocator else std.heap.page_allocator;
const Stream = @import("Stream.zig");
const is_windows = @import("builtin").os.tag == .windows;
const Session = if (is_windows) @import("Session.zig") else struct {};
const Surface = struct {
    mutex: std.Io.Mutex = .init,
    session: if (is_windows) ?*Session else void = if (is_windows) null else {},
    closing: bool = false,
    external: bool = false,
    outbound: std.ArrayList(u8) = .empty,
    terminal: vt.Terminal,
    stream: Stream.Stream,
    metadata: Stream.Metadata,
    render: vt.RenderState = .empty,
    revision: u64 = 1,
    failed: bool = false,
};
const Status = enum(c_int) { ok, invalid_argument, invalid_handle, out_of_memory, buffer_too_small, limit, failed, io_error, unsupported, busy };
var mutex: std.Io.Mutex = .init;
var surfaces: std.AutoHashMapUnmanaged(u64, *Surface) = .empty;
var next_handle: u64 = 1;

fn dimensions(cols: u32, rows: u32) bool {
    return cols > 0 and rows > 0 and cols <= 1000 and rows <= 1000;
}

pub export fn ion_core_abi_version() u32 {
    return 1;
}

pub export fn ion_core_status_message(code: c_int) [*:0]const u8 {
    return switch (code) {
        0 => "ok",
        1 => "invalid argument or dimensions (1..1000)",
        2 => "invalid or closed surface handle",
        3 => "out of memory",
        4 => "output buffer too small; required size returned",
        5 => "surface limit (64) reached",
        6 => "surface state failed; destroy and recreate",
        7 => "Windows session or I/O operation failed",
        8 => "operation requires Windows",
        9 => "session closing, already started, or input queue full; retry where applicable",
        else => "unknown status",
    };
}

pub export fn ion_core_surface_create(cols: u32, rows: u32, out: ?*u64) Status {
    return ion_core_surface_create_config(cols, rows, 1000, out);
}
pub export fn ion_core_surface_create_config(cols: u32, rows: u32, scrollback_bytes: u32, out: ?*u64) Status {
    if (scrollback_bytes > 256 * 1024 * 1024) return .invalid_argument;
    const result = out orelse return .invalid_argument;
    result.* = 0;
    if (!dimensions(cols, rows)) return .invalid_argument;
    mutex.lockUncancelable(host_io.get());
    defer mutex.unlock(host_io.get());
    if (surfaces.count() >= 64 or next_handle == std.math.maxInt(u64)) return .limit;
    const s = alloc.create(Surface) catch return .out_of_memory;
    s.terminal = vt.Terminal.init(host_io.get(), alloc, .{
        .cols = @intCast(cols),
        .rows = @intCast(rows),
        .max_scrollback_bytes = scrollback_bytes,
    }) catch {
        alloc.destroy(s);
        return .out_of_memory;
    };
    s.mutex = .init;
    s.closing = false;
    s.external = false;
    s.outbound = .empty;
    if (is_windows) s.session = null;
    s.metadata = .{};
    s.stream = .init(.{ .allocator = alloc, .handler = .{ .terminal = &s.terminal, .userdata = s, .reply = reply, .metadata = &s.metadata } });
    s.render = .empty;
    s.revision = 1;
    s.terminal.colors.foreground.default = .{ .r = 0xd8, .g = 0xde, .b = 0xe9 };
    s.terminal.colors.background.default = .{ .r = 0x10, .g = 0x14, .b = 0x20 };
    s.failed = false;
    const handle = next_handle;
    surfaces.put(alloc, handle, s) catch {
        s.stream.deinit();
        s.terminal.deinit(alloc);
        alloc.destroy(s);
        return .out_of_memory;
    };
    next_handle += 1;
    result.* = handle;
    return .ok;
}

pub export fn ion_core_surface_destroy(handle: u64) Status {
    mutex.lockUncancelable(host_io.get());
    const s = surfaces.get(handle) orelse {
        mutex.unlock(host_io.get());
        return .invalid_handle;
    };
    if (s.closing) {
        mutex.unlock(host_io.get());
        return .busy;
    }
    _ = surfaces.remove(handle);
    if (surfaces.count() == 0) {
        surfaces.deinit(alloc);
        surfaces = .empty;
    }
    mutex.unlock(host_io.get());
    if (is_windows) if (s.session) |session| session.destroy();
    s.outbound.deinit(alloc);
    s.render.deinit(alloc);
    s.stream.deinit();
    s.terminal.deinit(alloc);
    alloc.destroy(s);
    return .ok;
}

pub export fn ion_core_surface_feed(handle: u64, bytes: ?[*]const u8, len: usize) Status {
    if ((bytes == null and len != 0) or len > 1024 * 1024) return .invalid_argument;
    mutex.lockUncancelable(host_io.get());
    defer mutex.unlock(host_io.get());
    const s = surfaces.get(handle) orelse return .invalid_handle;
    if (s.closing) return .busy;
    if (is_windows) if (s.session != null) return .busy; // Live output is owned by the reader.
    s.mutex.lockUncancelable(host_io.get());
    defer s.mutex.unlock(host_io.get());
    if (s.failed) return .failed;
    s.revision +%= 1;
    s.stream.nextSlice(if (bytes) |p| p[0..len] else "");
    if (s.stream.handler.failed) {
        s.failed = true;
        return .failed;
    }
    return .ok;
}

pub export fn ion_core_surface_resize(handle: u64, cols: u32, rows: u32) Status {
    if (!dimensions(cols, rows)) return .invalid_argument;
    mutex.lockUncancelable(host_io.get());
    defer mutex.unlock(host_io.get());
    const s = surfaces.get(handle) orelse return .invalid_handle;
    if (s.closing) return .busy;
    if (is_windows) if (s.session) |session| session.resize(@intCast(cols), @intCast(rows)) catch return .io_error;
    s.mutex.lockUncancelable(host_io.get());
    defer s.mutex.unlock(host_io.get());
    if (s.failed) return .failed;
    s.revision +%= 1;
    s.terminal.resize(alloc, .{ .cols = @intCast(cols), .rows = @intCast(rows) }) catch {
        s.failed = true;
        return .failed;
    };
    return .ok;
}

/// Change defaults without resetting the screen or application-selected colors.
pub export fn ion_core_surface_colors(handle: u64, foreground: u32, background: u32) Status {
    if (foreground > 0xffffff or background > 0xffffff) return .invalid_argument;
    mutex.lockUncancelable(host_io.get());
    defer mutex.unlock(host_io.get());
    const s = surfaces.get(handle) orelse return .invalid_handle;
    if (s.closing) return .busy;
    s.mutex.lockUncancelable(host_io.get());
    defer s.mutex.unlock(host_io.get());
    if (s.failed) return .failed;
    s.terminal.colors.foreground.default = .{ .r = @intCast(foreground >> 16), .g = @intCast((foreground >> 8) & 255), .b = @intCast(foreground & 255) };
    s.terminal.colors.background.default = .{ .r = @intCast(background >> 16), .g = @intCast((background >> 8) & 255), .b = @intCast(background & 255) };
    s.revision +%= 1;
    return .ok;
}

// Additive, size/version checked theme ABI; OSC overrides remain in force.
pub const ThemeV1 = extern struct {
    size: u32,
    version: u32,
    foreground: u32,
    background: u32,
    cursor_background: u32,
    cursor_foreground: u32,
    selection_background: u32,
    selection_foreground: u32,
    palette: [16]u32,
};
fn themeRGB(value: u32) vt.color.RGB {
    return .{ .r = @intCast(value >> 16), .g = @intCast((value >> 8) & 255), .b = @intCast(value & 255) };
}
pub export fn ion_core_surface_theme(handle: u64, value: ?*const ThemeV1) Status {
    const t = value orelse return .invalid_argument;
    if (t.size != @sizeOf(ThemeV1) or t.version != 1) return .invalid_argument;
    for ([_]u32{ t.foreground, t.background, t.cursor_background, t.cursor_foreground, t.selection_background, t.selection_foreground }) |c| if (c > 0xffffff) return .invalid_argument;
    for (t.palette) |c| if (c > 0xffffff) return .invalid_argument;
    mutex.lockUncancelable(host_io.get());
    defer mutex.unlock(host_io.get());
    const s = surfaces.get(handle) orelse return .invalid_handle;
    s.mutex.lockUncancelable(host_io.get());
    defer s.mutex.unlock(host_io.get());
    if (s.failed) return .failed;
    var palette = vt.color.default;
    for (t.palette, 0..) |c, idx| palette[idx] = themeRGB(c);
    s.terminal.colors.palette.changeDefault(alloc, palette) catch return .out_of_memory;
    s.terminal.colors.foreground.default = themeRGB(t.foreground);
    s.terminal.colors.background.default = themeRGB(t.background);
    s.terminal.colors.cursor.default = themeRGB(t.cursor_background);
    s.terminal.flags.dirty.palette = true;
    s.revision +%= 1;
    return .ok;
}

/// Diagnostic UTF-8 snapshot, copied to host-owned memory. No NUL terminator.
/// With concurrent mutation between size/read, callers must retry status 4.
pub export fn ion_core_surface_read(handle: u64, bytes: ?[*]u8, capacity: usize, written: ?*usize) Status {
    const size = written orelse return .invalid_argument;
    size.* = 0;
    if (bytes == null and capacity != 0) return .invalid_argument;
    mutex.lockUncancelable(host_io.get());
    defer mutex.unlock(host_io.get());
    const s = surfaces.get(handle) orelse return .invalid_handle;
    if (s.closing) return .busy;
    s.mutex.lockUncancelable(host_io.get());
    defer s.mutex.unlock(host_io.get());
    if (s.failed) return .failed;
    var writer: std.Io.Writer.Allocating = .init(alloc);
    defer writer.deinit();
    const formatter: vt.formatter.TerminalFormatter = .init(&s.terminal, .plain);
    formatter.format(&writer.writer) catch return .out_of_memory;
    const data = writer.writer.buffered();
    size.* = data.len;
    if (capacity < data.len) return .buffer_too_small;
    if (bytes) |p| @memcpy(p[0..data.len], data);
    return .ok;
}

/// Lightweight atomic metadata snapshot, independent of rendering/viewport.
pub export fn ion_core_surface_metadata(handle: u64, bytes: ?[*]u8, capacity: usize, written: ?*usize) Status {
    const size = written orelse return .invalid_argument;
    size.* = 0;
    if (bytes == null and capacity != 0) return .invalid_argument;
    mutex.lockUncancelable(host_io.get());
    defer mutex.unlock(host_io.get());
    const s = surfaces.get(handle) orelse return .invalid_handle;
    if (s.closing) return .busy;
    s.mutex.lockUncancelable(host_io.get());
    defer s.mutex.unlock(host_io.get());
    if (s.failed) return .failed;
    var writer: std.Io.Writer.Allocating = .init(alloc);
    defer writer.deinit();
    s.metadata.write(&writer.writer) catch return .out_of_memory;
    const data = writer.writer.buffered();
    size.* = data.len;
    if (capacity < data.len) return .buffer_too_small;
    if (bytes) |p| @memcpy(p[0..data.len], data);
    return .ok;
}

/// Drain bounded host requests only after a successful complete copy.
pub export fn ion_core_surface_cursor(handle: u64, style: u32, blink: u32) Status {
    if (style > 2 or blink > 1) return .invalid_argument;
    mutex.lockUncancelable(host_io.get());
    defer mutex.unlock(host_io.get());
    const s = surfaces.get(handle) orelse return .invalid_handle;
    if (s.closing) return .busy;
    s.mutex.lockUncancelable(host_io.get());
    defer s.mutex.unlock(host_io.get());
    s.metadata.cursor_default = switch (style) {
        1 => .bar,
        2 => .underline,
        else => .block,
    };
    s.metadata.cursor_blink_default = blink == 1;
    if (!s.metadata.cursor_override) {
        s.terminal.screens.active.cursor.cursor_style = s.metadata.cursor_default;
        if (!s.metadata.blink_override) s.terminal.modes.set(.cursor_blinking, blink == 1);
    }
    s.revision +%= 1;
    return .ok;
}
pub export fn ion_core_surface_events(handle: u64, bytes: ?[*]u8, capacity: usize, written: ?*usize) Status {
    const size = written orelse return .invalid_argument;
    size.* = 0;
    if (bytes == null and capacity != 0) return .invalid_argument;
    mutex.lockUncancelable(host_io.get());
    defer mutex.unlock(host_io.get());
    const s = surfaces.get(handle) orelse return .invalid_handle;
    if (s.closing) return .busy;
    s.mutex.lockUncancelable(host_io.get());
    defer s.mutex.unlock(host_io.get());
    var writer: std.Io.Writer.Allocating = .init(alloc);
    defer writer.deinit();
    writer.writer.writeByte('[') catch return .out_of_memory;
    for (s.metadata.clipboard[0..s.metadata.clipboard_count], 0..) |item, i| {
        if (i != 0) writer.writer.writeByte(',') catch return .out_of_memory;
        std.json.Stringify.value(item.data[0..item.len], .{}, &writer.writer) catch return .out_of_memory;
    }
    writer.writer.writeByte(']') catch return .out_of_memory;
    const data = writer.writer.buffered();
    size.* = data.len;
    if (capacity < data.len) return .buffer_too_small;
    if (bytes) |p| @memcpy(p[0..data.len], data);
    s.metadata.clipboard_count = 0;
    return .ok;
}
pub export fn ion_core_surface_reply(handle: u64, bytes: ?[*]const u8, len: usize) Status {
    if (bytes == null or len > 24000) return .invalid_argument;
    mutex.lockUncancelable(host_io.get());
    defer mutex.unlock(host_io.get());
    const s = surfaces.get(handle) orelse return .invalid_handle;
    if (s.closing) return .busy;
    s.mutex.lockUncancelable(host_io.get());
    defer s.mutex.unlock(host_io.get());
    reply(s, bytes.?[0..len]) catch return .busy;
    return .ok;
}

pub export fn ion_core_surface_revision(handle: u64, out: ?*u64) Status {
    const result = out orelse return .invalid_argument;
    mutex.lockUncancelable(host_io.get());
    defer mutex.unlock(host_io.get());
    const s = surfaces.get(handle) orelse return .invalid_handle;
    s.mutex.lockUncancelable(host_io.get());
    defer s.mutex.unlock(host_io.get());
    result.* = s.revision;
    return .ok;
}
/// Atomic copy of a renderer-neutral viewport frame. JSON UTF-8, no NUL.
pub export fn ion_core_surface_frame(handle: u64, bytes: ?[*]u8, capacity: usize, written: ?*usize) Status {
    const size = written orelse return .invalid_argument;
    size.* = 0;
    if (bytes == null and capacity != 0) return .invalid_argument;
    mutex.lockUncancelable(host_io.get());
    defer mutex.unlock(host_io.get());
    const s = surfaces.get(handle) orelse return .invalid_handle;
    if (s.closing) return .busy;
    s.mutex.lockUncancelable(host_io.get());
    defer s.mutex.unlock(host_io.get());
    if (s.failed) return .failed;
    if (@as(usize, s.terminal.cols) * s.terminal.rows > 100000) return .limit;
    var writer: std.Io.Writer.Allocating = .init(alloc);
    defer writer.deinit();
    @import("Frame.zig").write(alloc, &s.terminal, &s.render, &writer.writer) catch return .out_of_memory;
    const data = writer.writer.buffered();
    size.* = data.len;
    if (capacity < data.len) return .buffer_too_small;
    if (bytes) |p| @memcpy(p[0..data.len], data);
    return .ok;
}
pub export fn ion_core_surface_scroll(handle: u64, delta: i32) Status {
    mutex.lockUncancelable(host_io.get());
    defer mutex.unlock(host_io.get());
    const s = surfaces.get(handle) orelse return .invalid_handle;
    if (s.closing) return .busy;
    s.mutex.lockUncancelable(host_io.get());
    defer s.mutex.unlock(host_io.get());
    s.revision +%= 1;
    s.terminal.scrollViewport(.{ .delta = delta });
    return .ok;
}

/// Input events use the shared Ghostty key/paste encoder and current modes.
pub export fn ion_core_surface_input(handle: u64, bytes: ?[*]const u8, len: usize) Status {
    if (bytes == null or len == 0 or len > 32768) return .invalid_argument;
    const Event = @import("Input.zig").Event;
    const parsed = std.json.parseFromSlice(Event, alloc, bytes.?[0..len], .{}) catch return .invalid_argument;
    defer parsed.deinit();
    const e = parsed.value;
    if (!std.unicode.utf8ValidateSlice(e.text) or e.mods > 15) return .invalid_argument;
    mutex.lockUncancelable(host_io.get());
    defer mutex.unlock(host_io.get());
    const s = surfaces.get(handle) orelse return .invalid_handle;
    if (s.closing) return .busy;
    if (!s.external and !(if (is_windows) s.session != null else false)) return .invalid_argument;
    s.mutex.lockUncancelable(host_io.get());
    defer s.mutex.unlock(host_io.get());
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    @import("Input.zig").encode(alloc, &s.terminal, e, &out.writer) catch |err| return switch (err) {
        error.Unsupported => .unsupported,
        error.OutOfMemory => .out_of_memory,
        else => .invalid_argument,
    };
    if (std.mem.eql(u8, e.kind, "key") or std.mem.eql(u8, e.kind, "paste")) s.revision +%= 1;
    if (s.external) {
        enqueue(s, out.writer.buffered()) catch |err| return if (err == error.Backpressure) .busy else .out_of_memory;
    } else if (is_windows) s.session.?.send(out.writer.buffered()) catch |err| return if (err == error.Backpressure) .busy else .io_error;
    return .ok;
}
fn enqueue(s: *Surface, bytes: []const u8) !void {
    if (bytes.len > 256 * 1024 - s.outbound.items.len) return error.Backpressure;
    try s.outbound.appendSlice(alloc, bytes);
}
fn reply(ptr: *anyopaque, bytes: []const u8) !void {
    const s: *Surface = @ptrCast(@alignCast(ptr));
    if (s.external) try enqueue(s, bytes) else if (is_windows) {
        if (s.session) |session| try session.send(bytes);
    }
}
/// Switch a sessionless surface to host-owned SSH byte transport.
pub export fn ion_core_surface_external(handle: u64) Status {
    mutex.lockUncancelable(host_io.get());
    defer mutex.unlock(host_io.get());
    const s = surfaces.get(handle) orelse return .invalid_handle;
    if (s.closing or (if (is_windows) s.session != null else false)) return .busy;
    s.external = true;
    return .ok;
}
/// Consume at most capacity encoded bytes, including VT responses. No text transcoding.
pub export fn ion_core_surface_output(handle: u64, bytes: ?[*]u8, capacity: usize, written: ?*usize) Status {
    const size = written orelse return .invalid_argument;
    size.* = 0;
    if (bytes == null or capacity == 0 or capacity > 65536) return .invalid_argument;
    mutex.lockUncancelable(host_io.get());
    defer mutex.unlock(host_io.get());
    const s = surfaces.get(handle) orelse return .invalid_handle;
    if (!s.external) return .invalid_argument;
    s.mutex.lockUncancelable(host_io.get());
    defer s.mutex.unlock(host_io.get());
    const n = @min(capacity, s.outbound.items.len);
    @memcpy(bytes.?[0..n], s.outbound.items[0..n]);
    std.mem.copyForwards(u8, s.outbound.items[0 .. s.outbound.items.len - n], s.outbound.items[n..]);
    s.outbound.items.len -= n;
    size.* = n;
    return .ok;
}
fn onOutput(ptr: *anyopaque, bytes: []const u8) void {
    const s: *Surface = @ptrCast(@alignCast(ptr));
    s.mutex.lockUncancelable(host_io.get());
    defer s.mutex.unlock(host_io.get());
    s.revision +%= 1;
    if (s.failed) return;
    s.stream.nextSlice(bytes);
    s.failed = s.stream.handler.failed;
}
const Launch = struct {
    executable: []const u8,
    argv: []const []const u8 = &.{},
    cwd: ?[]const u8 = null,
    env: []const struct { name: []const u8, value: []const u8 } = &.{},
};
pub export fn ion_core_session_start(handle: u64, json: ?[*]const u8, len: usize) Status {
    if (!is_windows) return .unsupported;
    const input = json orelse return .invalid_argument;
    if (len == 0 or len > 65536) return .invalid_argument;
    const options = std.json.parseFromSlice(Launch, alloc, input[0..len], .{ .allocate = .alloc_always }) catch return .invalid_argument;
    defer options.deinit();
    const value = options.value;
    if (!std.fs.path.isAbsolute(value.executable) or value.argv.len > 128) return .invalid_argument;
    if (value.cwd) |cwd| if (!std.fs.path.isAbsolute(cwd)) return .invalid_argument;
    const argv = alloc.alloc([]const u8, value.argv.len + 1) catch return .out_of_memory;
    defer alloc.free(argv);
    argv[0] = value.executable;
    @memcpy(argv[1..], value.argv);
    var environment = (std.process.Environ{ .block = .global }).createMap(alloc) catch return .io_error;
    defer environment.deinit();
    for (value.env) |item| {
        if (item.name.len == 0 or std.mem.indexOfAny(u8, item.name, "=\x00") != null or std.mem.indexOfScalar(u8, item.value, 0) != null) return .invalid_argument;
        environment.put(item.name, item.value) catch return .out_of_memory;
    }
    mutex.lockUncancelable(host_io.get());
    defer mutex.unlock(host_io.get());
    const s = surfaces.get(handle) orelse return .invalid_handle;
    if (s.closing or s.session != null or s.external) return .busy;
    if (s.failed) return .failed;
    const session = Session.create(.{ .path = value.executable, .args = argv, .cwd = value.cwd, .env = &environment }, s.terminal.cols, s.terminal.rows, s, onOutput) catch return .io_error;
    s.mutex.lockUncancelable(host_io.get());
    s.session = session;
    s.mutex.unlock(host_io.get());
    session.startThreads() catch {
        s.mutex.lockUncancelable(host_io.get());
        s.session = null;
        s.mutex.unlock(host_io.get());
        session.destroy();
        return .io_error;
    };
    return .ok;
}
pub export fn ion_core_session_write(handle: u64, bytes: ?[*]const u8, len: usize) Status {
    if (!is_windows) return .unsupported;
    if ((bytes == null and len != 0) or len > 65536) return .invalid_argument;
    mutex.lockUncancelable(host_io.get());
    defer mutex.unlock(host_io.get());
    const s = surfaces.get(handle) orelse return .invalid_handle;
    if (s.closing) return .busy;
    const session = s.session orelse return .invalid_argument;
    session.send(if (bytes) |p| p[0..len] else "") catch |err| return if (err == error.Backpressure) .busy else .io_error;
    return .ok;
}
pub const SessionState = extern struct { running: u32, exit_code: u32, io_error: u32, output_done: u32 };
pub export fn ion_core_session_contains_process(handle: u64, process: usize, member: ?*u32) Status {
    const result = member orelse return .invalid_argument;
    result.* = 0;
    if (!is_windows) return .unsupported;
    if (process == 0 or process == std.math.maxInt(usize)) return .invalid_argument;
    mutex.lockUncancelable(host_io.get());
    defer mutex.unlock(host_io.get());
    const s = surfaces.get(handle) orelse return .invalid_handle;
    if (s.closing) return .busy;
    const session = s.session orelse return .invalid_argument;
    result.* = if (session.containsProcess(@ptrFromInt(process)) catch return .io_error) 1 else 0;
    return .ok;
}
pub export fn ion_core_session_poll(handle: u64, state: ?*SessionState) Status {
    if (!is_windows) return .unsupported;
    const result = state orelse return .invalid_argument;
    result.* = .{ .running = 0, .exit_code = 0, .io_error = 0, .output_done = 0 };
    mutex.lockUncancelable(host_io.get());
    defer mutex.unlock(host_io.get());
    const s = surfaces.get(handle) orelse return .invalid_handle;
    if (s.closing) return .busy;
    const session = s.session orelse return .invalid_argument;
    const code = session.poll() catch return .io_error;
    result.* = .{ .running = if (code == null) 1 else 0, .exit_code = code orelse 0, .io_error = session.io_error.load(.acquire), .output_done = if (session.reader_done.load(.acquire)) 1 else 0 };
    return .ok;
}
pub export fn ion_core_session_close(handle: u64) Status {
    if (!is_windows) return .unsupported;
    mutex.lockUncancelable(host_io.get());
    const s = surfaces.get(handle) orelse {
        mutex.unlock(host_io.get());
        return .invalid_handle;
    };
    if (s.closing) {
        mutex.unlock(host_io.get());
        return .busy;
    }
    const session = s.session orelse {
        mutex.unlock(host_io.get());
        return .ok;
    };
    s.closing = true;
    s.mutex.lockUncancelable(host_io.get());
    s.session = null;
    s.mutex.unlock(host_io.get());
    mutex.unlock(host_io.get());
    session.destroy();
    mutex.lockUncancelable(host_io.get());
    s.closing = false;
    mutex.unlock(host_io.get());
    return .ok;
}

test "Windows core real VT stream ownership and stale handle" {
    const t = std.testing;
    var handle: u64 = 99;
    try t.expectEqual(Status.invalid_argument, ion_core_surface_create(0, 24, &handle));
    try t.expectEqual(@as(u64, 0), handle);
    try t.expectEqual(Status.ok, ion_core_surface_create(80, 24, &handle));
    const text = "\x1b[31mIon\x1b[0m\r\n中文";
    for (text) |byte| try t.expectEqual(Status.ok, ion_core_surface_feed(handle, @ptrCast(&byte), 1));
    var size: usize = 0;
    try t.expectEqual(Status.buffer_too_small, ion_core_surface_read(handle, null, 0, &size));
    var buf: [128]u8 = undefined;
    try t.expectEqual(Status.ok, ion_core_surface_read(handle, &buf, buf.len, &size));
    try t.expectEqualStrings("Ion\n中文", buf[0..size]);
    try t.expectEqual(Status.ok, ion_core_surface_resize(handle, 40, 10));
    try t.expectEqual(Status.ok, ion_core_surface_destroy(handle));
    try t.expectEqual(Status.invalid_handle, ion_core_surface_destroy(handle));
    try t.expectEqual(Status.invalid_handle, ion_core_surface_feed(handle, null, 0));
}

test "Windows core isolated surfaces, buffers, cursor and alternate screen" {
    const t = std.testing;
    var a: u64 = 0;
    var b: u64 = 0;
    try t.expectEqual(Status.ok, ion_core_surface_create(80, 24, &a));
    defer _ = ion_core_surface_destroy(a);
    try t.expectEqual(Status.ok, ion_core_surface_create(80, 24, &b));
    defer _ = ion_core_surface_destroy(b);
    try t.expect(a != b);
    const cursor = "hello\r\x1b[2CXY";
    try t.expectEqual(Status.ok, ion_core_surface_feed(a, cursor, cursor.len));
    var buf: [128]u8 = @splat(0xaa);
    var len: usize = 0;
    try t.expectEqual(Status.buffer_too_small, ion_core_surface_read(a, &buf, 1, &len));
    try t.expectEqual(@as(u8, 0xaa), buf[0]);
    try t.expectEqual(Status.ok, ion_core_surface_read(a, &buf, buf.len, &len));
    try t.expectEqualStrings("heXYo", buf[0..len]);
    try t.expectEqual(Status.ok, ion_core_surface_read(b, null, 0, &len));
    try t.expectEqual(@as(usize, 0), len);
    const alternate = "\x1b[?1049hALT\x1b[?1049l";
    try t.expectEqual(Status.ok, ion_core_surface_feed(a, alternate, alternate.len));
    try t.expectEqual(Status.ok, ion_core_surface_read(a, &buf, buf.len, &len));
    try t.expectEqualStrings("heXYo", buf[0..len]);
    try t.expectEqual(Status.invalid_argument, ion_core_surface_feed(a, null, 1));
    try t.expectEqual(Status.invalid_argument, ion_core_surface_resize(a, 1001, 10));
    try t.expectEqual(Status.invalid_argument, ion_core_surface_read(a, null, 1, &len));
    try t.expectEqual(Status.invalid_argument, ion_core_surface_create(80, 24, null));
}

test "Windows core resize allocation failure preserves destruction" {
    var failing: std.testing.FailingAllocator = .init(std.testing.allocator, .{});
    const allocator = failing.allocator();
    var terminal = try vt.Terminal.init(host_io.get(), allocator, .{ .cols = 80, .rows = 24 });
    defer terminal.deinit(allocator);
    failing.fail_index = failing.alloc_index;
    try std.testing.expectError(error.OutOfMemory, terminal.resize(allocator, .{ .cols = 1000, .rows = 24 }));
}

test "Windows core viewport frame contains styles, graphemes and wide cells" {
    const t = std.testing;
    var h: u64 = 0;
    try t.expectEqual(Status.ok, ion_core_surface_create(20, 4, &h));
    defer _ = ion_core_surface_destroy(h);
    const text = "\x1b[38;2;17;34;51;48;2;68;85;102;1mA\x1b[0m中😀e\u{0301}";
    try t.expectEqual(Status.ok, ion_core_surface_feed(h, text.ptr, text.len));
    var size: usize = 0;
    try t.expectEqual(Status.buffer_too_small, ion_core_surface_frame(h, null, 0, &size));
    const bytes = try t.allocator.alloc(u8, size);
    defer t.allocator.free(bytes);
    try t.expectEqual(Status.ok, ion_core_surface_frame(h, bytes.ptr, bytes.len, &size));
    const parsed = try std.json.parseFromSlice(std.json.Value, t.allocator, bytes[0..size], .{});
    defer parsed.deinit();
    const cells = parsed.value.object.get("cells").?.array.items;
    try t.expectEqual(@as(i64, 0x101420), parsed.value.object.get("background").?.integer);
    try t.expectEqualStrings("A", cells[0].object.get("text").?.string);
    try t.expectEqual(@as(i64, 1), cells[0].object.get("flags").?.integer);
    try t.expectEqual(@as(i64, 0x112233), cells[0].object.get("fg").?.integer);
    try t.expectEqual(@as(i64, 0x445566), cells[0].object.get("bg").?.integer);
    try t.expectEqualStrings("中", cells[1].object.get("text").?.string);
    try t.expectEqual(@as(i64, 2), cells[1].object.get("width").?.integer);
    try t.expectEqualStrings("😀", cells[2].object.get("text").?.string);
    try t.expectEqual(@as(i64, 3), cells[2].object.get("x").?.integer);
    try t.expectEqualStrings("e\u{0301}", cells[3].object.get("text").?.string);
    try t.expectEqual(Status.ok, ion_core_surface_resize(h, 10, 6));
    try t.expectEqual(Status.ok, ion_core_surface_scroll(h, -1));
}

test "Windows core frame allocation failures preserve destruction" {
    // In-place growth depends on the host allocator's address layout. Force
    // the same allocate/copy path on every iteration of the failure sweep.
    const backing = std.testing.allocator;
    const deterministic: std.mem.Allocator = .{
        .ptr = backing.ptr,
        .vtable = &.{
            .alloc = backing.vtable.alloc,
            .resize = std.mem.Allocator.noResize,
            .remap = std.mem.Allocator.noRemap,
            .free = backing.vtable.free,
        },
    };
    try std.testing.checkAllAllocationFailures(deterministic, struct {
        fn run(a: std.mem.Allocator) !void {
            var terminal = try vt.Terminal.init(host_io.get(), std.testing.allocator, .{ .cols = 12, .rows = 3 });
            defer terminal.deinit(std.testing.allocator);
            var stream = terminal.vtStream();
            defer stream.deinit();
            stream.nextSlice("\x1b[31m中😀e\u{0301}\r\nsecond row");
            var state: vt.RenderState = .empty;
            defer state.deinit(a);
            var out: std.Io.Writer.Allocating = .init(a);
            defer out.deinit();
            @import("Frame.zig").write(a, &terminal, &state, &out.writer) catch |err| return switch (err) {
                error.WriteFailed => error.OutOfMemory,
                else => err,
            };
        }
    }.run, .{});
}

test "Windows core external SSH transport uses shared input and VT response bytes" {
    var handle: u64 = 0;
    try std.testing.expectEqual(Status.ok, ion_core_surface_create(80, 24, &handle));
    defer _ = ion_core_surface_destroy(handle);
    try std.testing.expectEqual(Status.ok, ion_core_surface_external(handle));
    const event = "{\"kind\":\"key\",\"key\":\"enter\"}";
    try std.testing.expectEqual(Status.ok, ion_core_surface_input(handle, event.ptr, event.len));
    var bytes: [128]u8 = undefined;
    var size: usize = 0;
    try std.testing.expectEqual(Status.ok, ion_core_surface_output(handle, &bytes, bytes.len, &size));
    try std.testing.expectEqualStrings("\r", bytes[0..size]);
    const query = "\x1b[6n";
    try std.testing.expectEqual(Status.ok, ion_core_surface_feed(handle, query.ptr, query.len));
    try std.testing.expectEqual(Status.ok, ion_core_surface_output(handle, &bytes, bytes.len, &size));
    try std.testing.expectEqualStrings("\x1b[1;1R", bytes[0..size]);
    try std.testing.expectEqual(Status.ok, ion_core_surface_output(handle, &bytes, bytes.len, &size));
    try std.testing.expectEqual(@as(usize, 0), size);
}

test "Windows core theme ABI defaults, OSC overrides, reset and frame colors" {
    const t = std.testing;
    var h: u64 = 0;
    try t.expectEqual(Status.ok, ion_core_surface_create(20, 4, &h));
    defer _ = ion_core_surface_destroy(h);
    var theme: ThemeV1 = .{ .size = @sizeOf(ThemeV1), .version = 1, .foreground = 0xabcdef, .background = 0x112233, .cursor_background = 0xff00ff, .cursor_foreground = 0, .selection_background = 1, .selection_foreground = 2, .palette = @splat(0x123456) };
    try t.expectEqual(Status.ok, ion_core_surface_theme(h, &theme));
    const s = surfaces.get(h).?;
    try t.expectEqual(themeRGB(0x123456), s.terminal.colors.palette.current[1]);
    const seq = "\x1b]4;1;#998877\x07\x1b]10;#556677\x07\x1b]12;#001122\x07";
    try t.expectEqual(Status.ok, ion_core_surface_feed(h, seq.ptr, seq.len));
    theme.palette[1] = 0x010203;
    theme.foreground = 0x222222;
    try t.expectEqual(Status.ok, ion_core_surface_theme(h, &theme));
    try t.expectEqual(themeRGB(0x998877), s.terminal.colors.palette.current[1]);
    try t.expectEqual(themeRGB(0x556677), s.terminal.colors.foreground.get().?);
    try t.expectEqual(themeRGB(0x001122), s.terminal.colors.cursor.get().?);
    const reset = "\x1b]104;1\x07\x1b]110\x07\x1b]112\x07";
    try t.expectEqual(Status.ok, ion_core_surface_feed(h, reset.ptr, reset.len));
    try t.expectEqual(themeRGB(0x010203), s.terminal.colors.palette.current[1]);
    try t.expectEqual(themeRGB(theme.foreground), s.terminal.colors.foreground.get().?);
    theme.foreground = 0x778899;
    try t.expectEqual(Status.ok, ion_core_surface_theme(h, &theme));
    try t.expectEqual(themeRGB(0x778899), s.terminal.colors.foreground.get().?);
    theme.version = 2;
    try t.expectEqual(Status.invalid_argument, ion_core_surface_theme(h, &theme));
    try t.expectEqual(themeRGB(0x010203), s.terminal.colors.palette.current[1]);
}

test "Windows core metadata reports survive fragmented UTF8 and stay isolated" {
    const t = std.testing;
    var a: u64 = 0;
    var b: u64 = 0;
    try t.expectEqual(Status.ok, ion_core_surface_create(80, 24, &a));
    defer _ = ion_core_surface_destroy(a);
    try t.expectEqual(Status.ok, ion_core_surface_create(80, 24, &b));
    defer _ = ion_core_surface_destroy(b);
    const report = "\x1b]2;项目 · vim\x07\x1b]7;file://workstation/C:/Projects/Ion\x1b\\\x1b]133;C;cmdline_url=vim\x07";
    for (report) |byte| try t.expectEqual(Status.ok, ion_core_surface_feed(a, @as([*]const u8, @ptrCast(&byte)), 1));
    var size: usize = 0;
    var buf: [8192]u8 = undefined;
    try t.expectEqual(Status.buffer_too_small, ion_core_surface_metadata(a, null, 0, &size));
    try t.expect(size > 0);
    try t.expectEqual(Status.ok, ion_core_surface_metadata(a, &buf, buf.len, &size));
    const parsed = try std.json.parseFromSlice(std.json.Value, t.allocator, buf[0..size], .{});
    defer parsed.deinit();
    try t.expectEqualStrings("项目 · vim", parsed.value.object.get("title").?.string);
    try t.expectEqualStrings("vim", parsed.value.object.get("job").?.string);
    try t.expect(parsed.value.object.get("commandRunning").?.bool);
    try t.expectEqual(Status.ok, ion_core_surface_metadata(b, &buf, buf.len, &size));
    try t.expect(std.mem.indexOf(u8, buf[0..size], "workstation") == null);
    const prompt = "\x1b]133;D;0\x07\x1b]133;A\x07";
    try t.expectEqual(Status.ok, ion_core_surface_feed(a, prompt.ptr, prompt.len));
    try t.expectEqual(Status.ok, ion_core_surface_metadata(a, &buf, buf.len, &size));
    try t.expect(std.mem.indexOf(u8, buf[0..size], "\"commandRunning\":false") != null);
    try t.expect(std.mem.indexOf(u8, buf[0..size], "\"title\":\"\"") != null);
    try t.expect(std.mem.indexOf(u8, buf[0..size], "file://workstation") != null);
    try t.expectEqual(Status.invalid_argument, ion_core_surface_metadata(a, null, 1, &size));
    try t.expectEqual(Status.invalid_handle, ion_core_surface_metadata(0, &buf, buf.len, &size));
}

test "Windows core configured cursor honors application modes and bounded host events" {
    const t = std.testing;
    var handle: u64 = 0;
    try t.expectEqual(Status.invalid_argument, ion_core_surface_create_config(80, 24, 268435457, &handle));
    try t.expectEqual(Status.ok, ion_core_surface_create_config(80, 24, 0, &handle));
    defer _ = ion_core_surface_destroy(handle);
    try t.expectEqual(Status.ok, ion_core_surface_cursor(handle, 1, 0));
    const input = "\x1b[?12h\x1b]52;c;?\x07\x1b]52;c;\xff\x07\x07";
    try t.expectEqual(Status.ok, ion_core_surface_feed(handle, input.ptr, input.len));
    try t.expectEqual(Status.ok, ion_core_surface_cursor(handle, 0, 0));
    var data: [1024]u8 = undefined;
    var n: usize = 0;
    try t.expectEqual(Status.buffer_too_small, ion_core_surface_events(handle, null, 0, &n));
    try t.expectEqual(Status.ok, ion_core_surface_events(handle, &data, data.len, &n));
    try t.expectEqualStrings("[\"?\"]", data[0..n]);
    try t.expectEqual(Status.ok, ion_core_surface_events(handle, &data, data.len, &n));
    try t.expectEqualStrings("[]", data[0..n]);
    const s = surfaces.get(handle).?;
    try t.expect(s.terminal.modes.get(.cursor_blinking));
    try t.expectEqual(@as(u64, 1), s.metadata.bells);
    const reset = "\x1bc";
    try t.expectEqual(Status.ok, ion_core_surface_feed(handle, reset.ptr, reset.len));
    try t.expectEqual(vt.Screen.CursorStyle.block, s.terminal.screens.active.cursor.cursor_style);
    try t.expect(!s.terminal.modes.get(.cursor_blinking));
}
