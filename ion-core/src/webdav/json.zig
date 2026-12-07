//! Strict, bounded JSON and the historical Foundation-compatible encoding.
const std = @import("std");
pub const Value = std.json.Value;
pub fn parse(a: std.mem.Allocator, bytes: []const u8, limit: usize) !std.json.Parsed(Value) {
    if (bytes.len == 0 or bytes.len > limit or !std.unicode.utf8ValidateSlice(bytes)) return error.invalid;
    var scanner = std.json.Scanner.initCompleteInput(a, bytes);
    defer scanner.deinit();
    var depth: usize = 0;
    var nodes: usize = 0;
    while (true) {
        const token = try scanner.next();
        switch (token) {
            .end_of_document => break,
            .object_begin, .array_begin => {
                depth += 1;
                if (depth > 16) return error.invalid;
            },
            .object_end, .array_end => {
                if (depth == 0) return error.invalid;
                depth -= 1;
            },
            else => {},
        }
        nodes += 1;
        if (nodes > 4096) return error.invalid;
    }
    return std.json.parseFromSlice(Value, a, bytes, .{ .duplicate_field_behavior = .@"error", .allocate = .alloc_always });
}
pub fn keys(v: Value, names: []const []const u8) !void {
    if (v != .object or v.object.count() != names.len) return error.invalid;
    for (names) |name| if (!v.object.contains(name)) return error.invalid;
}
pub fn string(v: Value, name: []const u8) ![]const u8 {
    if (v != .object) return error.invalid;
    const item = v.object.get(name) orelse return error.invalid;
    if (item != .string) return error.invalid;
    return item.string;
}
pub fn version(v: Value) !void {
    if (v != .object) return error.invalid;
    const value = v.object.get("version") orelse return error.invalid;
    if (value != .integer or value.integer != 1) return error.invalid;
}
pub fn quote(a: std.mem.Allocator, text: []const u8) ![]const u8 {
    if (!std.unicode.utf8ValidateSlice(text)) return error.invalid;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    try out.append(a, '"');
    for (text) |b| switch (b) {
        '"', '\\', '/' => {
            try out.append(a, '\\');
            try out.append(a, b);
        },
        8 => try out.appendSlice(a, "\\b"),
        9 => try out.appendSlice(a, "\\t"),
        10 => try out.appendSlice(a, "\\n"),
        12 => try out.appendSlice(a, "\\f"),
        13 => try out.appendSlice(a, "\\r"),
        0...7, 11, 14...31 => {
            try out.appendSlice(a, "\\u00");
            try out.append(a, "0123456789abcdef"[b >> 4]);
            try out.append(a, "0123456789abcdef"[b & 15]);
        },
        else => try out.append(a, b),
    };
    try out.append(a, '"');
    return out.toOwnedSlice(a);
}
