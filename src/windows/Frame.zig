//! Copy renderer-neutral terminal cells, never expose page pointers over the ABI.
const std = @import("std");
const vt = @import("../lib_vt.zig");
fn rgb(c: anytype) u32 {
    return (@as(u32, c.r) << 16) | (@as(u32, c.g) << 8) | c.b;
}
pub fn write(a: std.mem.Allocator, terminal: *vt.Terminal, state: *vt.RenderState, out: *std.Io.Writer) !void {
    try state.update(a, terminal);
    try out.print("{{\"cols\":{d},\"rows\":{d},\"background\":{d},\"cursorX\":{d},\"cursorY\":{d},\"cursorVisible\":{},\"cells\":[", .{ state.cols, state.rows, rgb(state.colors.background), if (state.cursor.viewport) |v| v.x else 0, if (state.cursor.viewport) |v| v.y else 0, state.cursor.visible and state.cursor.viewport != null });
    var text: std.Io.Writer.Allocating = .init(a);
    defer text.deinit();
    var first = true;
    for (state.row_data.items(.cells), 0..) |row, y| {
        const cells = row.slice();
        for (cells.items(.raw), 0..) |raw, x| {
            if (raw.wide == .spacer_tail or raw.wide == .spacer_head) continue;
            const style: vt.Style = if (raw.style_id != 0) cells.items(.style)[x] else .{};
            var fg = switch (style.fg_color) {
                .none => state.colors.foreground,
                .palette => |i| state.colors.palette[i],
                .rgb => |c| c,
            };
            var bg = style.bg(&raw, &state.colors.palette) orelse state.colors.background;
            if (style.flags.inverse) std.mem.swap(@TypeOf(fg), &fg, &bg);
            if (style.flags.invisible) fg = bg;
            if (style.flags.faint) {
                fg.r /= 2;
                fg.g /= 2;
                fg.b /= 2;
            }
            if (!first) try out.writeByte(',');
            first = false;
            const flags: u32 = (if (style.flags.bold) @as(u32, 1) else 0) | (if (style.flags.italic) @as(u32, 2) else 0) | (if (style.flags.underline != .none) @as(u32, 4) else 0) | (if (style.flags.strikethrough) @as(u32, 8) else 0);
            try out.print("{{\"x\":{d},\"y\":{d},\"width\":{d},\"fg\":{d},\"bg\":{d},\"flags\":{d},\"text\":", .{ x, y, if (raw.wide == .wide) @as(u32, 2) else 1, rgb(fg), rgb(bg), flags });
            text.clearRetainingCapacity();
            var buf: [4]u8 = undefined;
            const cp = raw.codepoint();
            const n = try std.unicode.utf8Encode(if (cp == 0) ' ' else cp, &buf);
            try text.writer.writeAll(buf[0..n]);
            if (raw.hasGrapheme()) for (cells.items(.grapheme)[x]) |extra| {
                const len = try std.unicode.utf8Encode(extra, &buf);
                try text.writer.writeAll(buf[0..len]);
            };
            try std.json.Stringify.value(text.writer.buffered(), .{}, out);
            try out.writeByte('}');
        }
    }
    try out.print("],\"cursorColor\":{d},\"cursorStyle\":\"{s}\",\"cursorBlink\":{}}}", .{ rgb(state.colors.cursor orelse state.colors.foreground), @tagName(state.cursor.visual_style), state.cursor.blinking });
}
