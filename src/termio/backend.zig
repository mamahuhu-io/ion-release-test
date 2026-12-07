const std = @import("std");
const Allocator = std.mem.Allocator;
const posix = std.posix;
const renderer = @import("../renderer.zig");
const terminal = @import("../terminal/main.zig");
const termio = @import("../termio.zig");
const ProcessInfo = @import("../pty.zig").ProcessInfo;

// The preallocation size for the write request pool. This should be big
// enough to satisfy most write requests. It must be a power of 2.
const WRITE_REQ_PREALLOC = std.math.pow(usize, 2, 5);

/// The kinds of backends.
pub const Kind = enum { exec, external };

/// Configuration for the various backend types.
pub const Config = union(Kind) {
    /// Exec uses posix exec to run a command with a pty.
    exec: termio.Exec.Config,
    external: External,
};

/// Backend implementations. A backend is responsible for owning the pty
/// behavior and providing read/write capabilities.
pub const Backend = union(Kind) {
    exec: termio.Exec,
    external: External,

    pub fn deinit(self: *Backend) void {
        switch (self.*) {
            .exec => |*exec| exec.deinit(),
            .external => {},
        }
    }

    pub fn initTerminal(self: *Backend, t: *terminal.Terminal) void {
        switch (self.*) {
            .exec => |*exec| exec.initTerminal(t),
            .external => {},
        }
    }

    pub fn threadEnter(
        self: *Backend,
        alloc: Allocator,
        io: *termio.Termio,
        td: *termio.Termio.ThreadData,
    ) !void {
        switch (self.*) {
            .exec => |*exec| try exec.threadEnter(alloc, io, td),
            .external => td.backend = .{ .external = {} },
        }
    }

    pub fn threadExit(self: *Backend, td: *termio.Termio.ThreadData) void {
        switch (self.*) {
            .exec => |*exec| exec.threadExit(td),
            .external => {},
        }
    }

    pub fn focusGained(
        self: *Backend,
        td: *termio.Termio.ThreadData,
        focused: bool,
    ) !void {
        switch (self.*) {
            .exec => |*exec| try exec.focusGained(td, focused),
            .external => {},
        }
    }

    pub fn resize(
        self: *Backend,
        grid_size: renderer.GridSize,
        screen_size: renderer.ScreenSize,
    ) !void {
        switch (self.*) {
            .exec => |*exec| try exec.resize(grid_size, screen_size),
            .external => |*external| if (external.resize) |callback| callback(external.userdata, grid_size.columns, grid_size.rows),
        }
    }

    pub fn queueWrite(
        self: *Backend,
        alloc: Allocator,
        td: *termio.Termio.ThreadData,
        data: []const u8,
        linefeed: bool,
    ) !void {
        switch (self.*) {
            .exec => |*exec| try exec.queueWrite(alloc, td, data, linefeed),
            .external => |*external| {
                external.writeData(data, linefeed);
            },
        }
    }

    pub fn childExitedAbnormally(
        self: *Backend,
        gpa: Allocator,
        t: *terminal.Terminal,
        exit_code: u32,
        runtime_ms: u64,
    ) !void {
        switch (self.*) {
            .exec => |*exec| try exec.childExitedAbnormally(
                gpa,
                t,
                exit_code,
                runtime_ms,
            ),
            .external => {},
        }
    }

    /// Get information about the process(es) attached to the backend. Returns
    /// `null` if there was an error getting the information or the information
    /// is not available on a particular platform.
    pub fn getProcessInfo(self: *Backend, comptime info: ProcessInfo) ?ProcessInfo.Type(info) {
        return switch (self.*) {
            .exec => |*exec| exec.getProcessInfo(info),
            .external => null,
        };
    }
};

/// Termio thread data. See termio.ThreadData for docs.
pub const ThreadData = union(Kind) {
    exec: termio.Exec.ThreadData,
    external: void,

    pub fn deinit(self: *ThreadData, alloc: Allocator) void {
        switch (self.*) {
            .exec => |*exec| exec.deinit(alloc),
            .external => {},
        }
    }

    pub fn changeConfig(self: *ThreadData, config: *termio.DerivedConfig) void {
        _ = self;
        _ = config;
    }
};

/// Host-owned byte transport. Callbacks run on the IO thread and must copy
/// borrowed bytes before returning. The host owns transport cancellation.
pub const External = struct {
    userdata: ?*anyopaque,
    write: *const fn (?*anyopaque, [*]const u8, usize) callconv(.c) void,
    resize: ?*const fn (?*anyopaque, u16, u16) callconv(.c) void,

    fn writeData(self: *const External, data: []const u8, linefeed: bool) void {
        if (!linefeed) {
            self.write(self.userdata, data.ptr, data.len);
            return;
        }
        var start: usize = 0;
        for (data, 0..) |byte, index| {
            if (byte != '\r') continue;
            self.write(self.userdata, data[start..].ptr, index + 1 - start);
            self.write(self.userdata, "\n", 1);
            start = index + 1;
        }
        if (start < data.len) self.write(self.userdata, data[start..].ptr, data.len - start);
    }
};

test "external transport preserves bytes and converts CR only in linefeed mode" {
    const Capture = struct {
        bytes: [128]u8 = undefined,
        len: usize = 0,
        fn write(raw: ?*anyopaque, bytes: [*]const u8, len: usize) callconv(.c) void {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            @memcpy(self.bytes[self.len..][0..len], bytes[0..len]);
            self.len += len;
        }
    };
    var capture: Capture = .{};
    const transport: External = .{ .userdata = &capture, .write = Capture.write, .resize = null };
    transport.writeData("a\rb\rc", true);
    try std.testing.expectEqualStrings("a\r\nb\r\nc", capture.bytes[0..capture.len]);
    capture.len = 0;
    transport.writeData("\x00\x1b[31m\r\n", false);
    try std.testing.expectEqualStrings("\x00\x1b[31m\r\n", capture.bytes[0..capture.len]);
    capture.len = 0;
    transport.writeData("abc", true);
    try std.testing.expectEqualStrings("abc", capture.bytes[0..capture.len]);
}
