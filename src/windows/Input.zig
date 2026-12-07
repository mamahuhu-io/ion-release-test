const std = @import("std");
const vt = @import("../lib_vt.zig");
pub const Event = struct { kind: []const u8 = "key", key: []const u8 = "unidentified", text: []const u8 = "", mods: u8 = 0, x: u16 = 0, y: u16 = 0, pixel_x: u16 = 0, pixel_y: u16 = 0, button: u8 = 0, release: bool = false, motion: bool = false, focused: bool = false };
pub fn encode(a: std.mem.Allocator, terminal: *vt.Terminal, e: Event, out: *std.Io.Writer) !void {
    if (std.mem.eql(u8, e.kind, "paste")) {
        const copy = a.dupe(u8, e.text) catch return error.OutOfMemory;
        defer a.free(copy);
        const parts = vt.input.encodePaste(copy, vt.input.PasteOptions.fromTerminal(terminal));
        for (parts) |part| out.writeAll(part) catch return error.OutOfMemory;
    } else if (std.mem.eql(u8, e.kind, "focus")) {
        if (terminal.modes.get(.focus_event)) out.writeAll(if (e.focused) "\x1b[I" else "\x1b[O") catch return error.OutOfMemory;
    } else if (std.mem.eql(u8, e.kind, "mouse")) {
        const mode = terminal.flags.mouse_event;
        if (mode == .none) return error.Unsupported;
        if ((e.button > 3 and e.button < 64) or e.button > 65 or e.x >= terminal.cols or e.y >= terminal.rows) return error.InvalidArgument;
        if (e.motion and (mode == .x10 or mode == .normal or (mode == .button and e.button == 3))) return;
        if (e.release and mode == .x10) return;
        var button: u32 = e.button;
        if (e.mods & 1 != 0) button |= 4;
        if (e.mods & 2 != 0) button |= 16;
        if (e.mods & 4 != 0) button |= 8;
        if (e.motion) button |= 32;
        const x: u32 = @as(u32, e.x) + 1;
        const y: u32 = @as(u32, e.y) + 1;
        switch (terminal.flags.mouse_format) {
            .sgr => out.print("\x1b[<{d};{d};{d}{c}", .{ button, x, y, if (e.release) @as(u8, 'm') else 'M' }) catch return error.OutOfMemory,
            .urxvt => out.print("\x1b[{d};{d};{d}M", .{ if (e.release) @as(u32, 35) else button + 32, x, y }) catch return error.OutOfMemory,
            .x10, .utf8 => {
                if (e.release) button = 3;
                tryMouse(out, button, x, y, terminal.flags.mouse_format == .utf8) catch return error.InvalidArgument;
            },
            .sgr_pixels => try out.print("\x1b[<{d};{d};{d}{c}", .{ button, @as(u32, e.pixel_x) + 1, @as(u32, e.pixel_y) + 1, if (e.release) @as(u8, 'm') else 'M' }),
        }
    } else if (std.mem.eql(u8, e.kind, "key")) {
        const key = std.meta.stringToEnum(vt.input.Key, e.key) orelse return error.InvalidArgument;
        const mods: vt.input.KeyMods = @bitCast(@as(u16, e.mods));
        vt.input.encodeKey(out, .{ .key = key, .mods = mods, .utf8 = e.text, .action = if (e.release) .release else .press }, vt.input.KeyEncodeOptions.fromTerminal(terminal)) catch return error.OutOfMemory;
        terminal.scrollViewport(.bottom);
    } else return error.InvalidArgument;
}

fn tryMouse(out: *std.Io.Writer, button: u32, x: u32, y: u32, utf8: bool) !void {
    try out.writeAll("\x1b[M");
    for ([3]u32{ button + 32, x + 32, y + 32 }) |value| {
        if (utf8) {
            var buf: [4]u8 = undefined;
            const n = try std.unicode.utf8Encode(@intCast(value), &buf);
            try out.writeAll(buf[0..n]);
        } else {
            if (value > 255) return error.CoordinateOverflow;
            try out.writeByte(@intCast(value));
        }
    }
}

test "Windows core input follows application cursor, paste, focus and mouse modes" {
    const t = std.testing;
    var terminal = try vt.Terminal.init(t.io, t.allocator, .{ .cols = 80, .rows = 24 });
    defer terminal.deinit(t.allocator);
    var stream = terminal.vtStream();
    defer stream.deinit();
    var out: std.Io.Writer.Allocating = .init(t.allocator);
    defer out.deinit();
    try encode(t.allocator, &terminal, .{ .key = "arrow_up" }, &out.writer);
    try t.expectEqualStrings("\x1b[A", out.writer.buffered());
    out.clearRetainingCapacity();
    stream.nextSlice("\x1b[?1h\x1b[?2004h\x1b[?1004h\x1b[?1000h\x1b[?1006h");
    try encode(t.allocator, &terminal, .{ .key = "arrow_up" }, &out.writer);
    try encode(t.allocator, &terminal, .{ .kind = "paste", .text = "中\x1b[31m" }, &out.writer);
    try encode(t.allocator, &terminal, .{ .kind = "focus", .focused = true }, &out.writer);
    try encode(t.allocator, &terminal, .{ .kind = "mouse", .x = 3, .y = 2, .mods = 2 }, &out.writer);
    try encode(t.allocator, &terminal, .{ .kind = "mouse", .x = 3, .y = 2, .release = true }, &out.writer);
    try t.expectEqualStrings("\x1bOA\x1b[200~中 [31m\x1b[201~\x1b[I\x1b[<16;4;3M\x1b[<0;4;3m", out.writer.buffered());
    out.clearRetainingCapacity();
    try encode(t.allocator, &terminal, .{ .kind = "mouse", .x = 3, .y = 2, .motion = true }, &out.writer);
    try t.expectEqual(@as(usize, 0), out.writer.buffered().len);
    stream.nextSlice("\x1b[?1000l");
    try t.expectError(error.Unsupported, encode(t.allocator, &terminal, .{ .kind = "mouse" }, &out.writer));
}
