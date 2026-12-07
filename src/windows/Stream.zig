//! Terminal-mutating stream plus bounded replies needed by local console apps.
const std = @import("std");
const host_io = @import("io.zig");
const ghostty = @import("../lib_vt.zig");
pub const Stream = ghostty.Stream(Handler);
// Owned, bounded UTF-8 metadata; never retain a slice into the stream parser.
pub const Metadata = struct {
    pub const Clipboard = struct { data: [22000]u8 = @splat(0), len: usize = 0 };
    clipboard: [4]Clipboard = @splat(.{}),
    clipboard_count: usize = 0,
    cursor_override: bool = false,
    blink_override: bool = false,
    cursor_default: ghostty.Screen.CursorStyle = .block,
    cursor_blink_default: bool = false,
    bells: u64 = 0,
    command_started: ?std.Io.Timestamp = null,
    command_duration: i64 = 0,
    commands: u64 = 0,
    title: [4096]u8 = undefined,
    title_len: usize = 0,
    pwd: [4096]u8 = undefined,
    pwd_len: usize = 0,
    job: [4096]u8 = undefined,
    job_len: usize = 0,
    command_running: bool = false,
    integrated: bool = false,
    fn set(dst: []u8, len: *usize, value: []const u8) void {
        // Reject overlong, invalid UTF-8 and control-bearing reports atomically.
        if (value.len > dst.len or !std.unicode.utf8ValidateSlice(value)) return;
        for (value) |c| if (c < 32 or c == 127) return;
        @memcpy(dst[0..value.len], value);
        len.* = value.len;
    }
    pub fn write(self: *const Metadata, out: *std.Io.Writer) !void {
        try std.json.Stringify.value(.{ .title = self.title[0..self.title_len], .pwd = self.pwd[0..self.pwd_len], .job = self.job[0..self.job_len], .commandRunning = self.command_running, .integrated = self.integrated, .bells = self.bells, .commands = self.commands, .commandDurationMs = self.command_duration }, .{}, out);
    }
};
pub const Handler = struct {
    terminal: *ghostty.Terminal,
    userdata: *anyopaque,
    reply: *const fn (*anyopaque, []const u8) anyerror!void,
    metadata: ?*Metadata = null,
    failed: bool = false,
    pub fn deinit(_: *Handler) void {}
    pub fn vt(self: *Handler, comptime action: ghostty.StreamAction.Tag, value: ghostty.StreamAction.Value(action)) void {
        if (self.failed) return;
        self.vtFallible(action, value) catch {
            self.failed = true;
        };
    }

    fn vtFallible(self: *Handler, comptime action: ghostty.StreamAction.Tag, value: ghostty.StreamAction.Value(action)) !void {
        if (self.metadata) |m| switch (action) {
            .full_reset => {
                m.cursor_override = false;
                m.blink_override = false;
                var reset_handler = self.terminal.vtHandler();
                reset_handler.vt(action, value);
                self.terminal.screens.active.cursor.cursor_style = m.cursor_default;
                self.terminal.modes.set(.cursor_blinking, m.cursor_blink_default);
                return;
            },
            .set_mode, .reset_mode => {
                if (value.mode == .cursor_blinking) m.blink_override = true;
            },
            .cursor_style => {
                m.cursor_override = value != .default;
                if (!m.cursor_override) {
                    m.blink_override = false;
                    self.terminal.screens.active.cursor.cursor_style = m.cursor_default;
                    self.terminal.modes.set(.cursor_blinking, m.cursor_blink_default);
                    return;
                }
            },
            .bell => {
                m.bells +%= 1;
                return;
            },
            .clipboard_contents => {
                // Only the regular clipboard selector; bounded, copied, no log.
                if (value.kind != 'c' or value.data.len > 22000 or m.clipboard_count == m.clipboard.len) return;
                if (!std.mem.eql(u8, value.data, "?")) for (value.data) |c| {
                    if (!std.ascii.isAlphanumeric(c) and c != '+' and c != '/' and c != '=') return;
                };
                var request = &m.clipboard[m.clipboard_count];
                @memset(&request.data, 0);
                @memcpy(request.data[0..value.data.len], value.data);
                request.len = value.data.len;
                m.clipboard_count += 1;
                return;
            },
            .window_title => Metadata.set(&m.title, &m.title_len, value.title),
            .report_pwd => Metadata.set(&m.pwd, &m.pwd_len, value.url),
            .semantic_prompt => {
                switch (value.action) {
                    .end_input_start_output => {
                        m.integrated = true;
                        m.command_running = true;
                        m.command_started = std.Io.Clock.awake.now(host_io.get());
                        var command: [4096]u8 = undefined;
                        var writer: std.Io.Writer = .fixed(&command);
                        value.writeCommandLine(&writer) catch {};
                        m.job_len = 0;
                        Metadata.set(&m.job, &m.job_len, writer.buffered());
                    },
                    .end_command, .fresh_line_new_prompt, .prompt_start => {
                        m.integrated = true;
                        if (m.command_running) {
                            m.commands +%= 1;
                            m.command_duration = 0;
                            if (m.command_started) |start| {
                                m.command_duration = start.durationTo(std.Io.Clock.awake.now(host_io.get())).toMilliseconds();
                            }
                        }
                        m.command_running = false;
                        m.job_len = 0;
                        // A command's OSC title must not survive into the next prompt.
                        m.title_len = 0;
                    },
                    else => {},
                }
            },
            else => {},
        };
        var buffer: [128]u8 = undefined;
        const text: []const u8 = switch (action) {
            .device_status => switch (value.request) {
                .operating_status => "\x1b[0n",
                .cursor_position => try std.fmt.bufPrint(&buffer, "\x1b[{d};{d}R", .{ self.terminal.screens.active.cursor.y + 1, self.terminal.screens.active.cursor.x + 1 }),
                .color_scheme => "\x1b[?997;1n",
                .cursor_position_extended, .visibility => return,
            },
            // Advertise only VT102/basic capabilities; do not claim graphics.
            .device_attributes => switch (value) {
                .primary => "\x1b[?6c",
                .secondary => "\x1b[>0;1;0c",
                .tertiary => "\x1bP!|00000000\x1b\\",
            },
            .size_report => switch (value) {
                .csi_18_t => try std.fmt.bufPrint(&buffer, "\x1b[8;{d};{d}t", .{ self.terminal.rows, self.terminal.cols }),
                else => return, // Pixel geometry is owned by the future renderer.
            },
            .request_mode => reply: {
                const tag: ghostty.modes.ModeTag = @bitCast(@intFromEnum(value.mode));
                break :reply try std.fmt.bufPrint(&buffer, "\x1b[{s}{d};{d}$y", .{ if (tag.ansi) "" else "?", tag.value, @as(u8, if (self.terminal.modes.get(value.mode)) 1 else 2) });
            },
            .request_mode_unknown => return,
            .kitty_keyboard_query => "\x1b[?0u",
            .xtversion => "\x1bP>|Ion Windows W1c\x1b\\",
            else => {
                var handler = self.terminal.vtHandler();
                return handler.vt(action, value);
            },
        };
        try self.reply(self.userdata, text);
    }
};
test "Windows stream fragmented queries reply from real cursor and dimensions" {
    const a = std.testing.allocator;
    var terminal = try ghostty.Terminal.init(std.testing.io, a, .{ .cols = 80, .rows = 24 });
    defer terminal.deinit(a);
    var output: std.ArrayList(u8) = .empty;
    defer output.deinit(a);
    var stream: Stream = .init(.{ .allocator = a, .handler = .{ .terminal = &terminal, .userdata = &output, .reply = struct {
        fn write(ptr: *anyopaque, bytes: []const u8) !void {
            const list: *std.ArrayList(u8) = @ptrCast(@alignCast(ptr));
            try list.appendSlice(std.testing.allocator, bytes);
        }
    }.write } });
    defer stream.deinit();
    const data = "abc\x1b[6n\x1b[5n\x1b[c\x1b[18t";
    for (data) |byte| stream.nextSlice(@as([*]const u8, @ptrCast(&byte))[0..1]);
    try std.testing.expectEqualStrings("\x1b[1;4R\x1b[0n\x1b[?6c\x1b[8;24;80t", output.items);
}

test "Windows stream metadata rejects invalid oversized or control reports" {
    var m: Metadata = .{};
    Metadata.set(&m.title, &m.title_len, "Stable");
    Metadata.set(&m.title, &m.title_len, "bad\nname");
    Metadata.set(&m.title, &m.title_len, "\xff");
    const huge: [4097]u8 = @splat('a');
    Metadata.set(&m.title, &m.title_len, &huge);
    try std.testing.expectEqualStrings("Stable", m.title[0..m.title_len]);
    Metadata.set(&m.title, &m.title_len, "");
    try std.testing.expectEqual(@as(usize, 0), m.title_len);
}
