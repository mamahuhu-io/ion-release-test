//! Schema handling for the GUI-managed configuration file.

const std = @import("std");
const global = @import("../global.zig");
const Config = @import("Config.zig");

pub const max_file_size = 1024 * 1024;

pub const Schema = union(enum) {
    /// A file created before GUI schema markers were introduced.
    legacy,
    current,
    older: u32,
    newer: u32,
    invalid,
};

/// Inspect GUI configuration contents without applying any settings.
///
/// The last `config-version` entry wins, matching normal configuration
/// parsing. A missing marker is the legacy schema and can be migrated when the
/// settings UI next saves the file.
pub fn inspect(contents: []const u8) Schema {
    var version: ?u32 = null;
    var lines = std.mem.splitScalar(u8, contents, '\n');
    while (lines.next()) |line_raw| {
        const line = std.mem.trim(u8, line_raw, &std.ascii.whitespace);
        if (line.len == 0 or line[0] == '#') continue;

        const separator = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = std.mem.trim(u8, line[0..separator], &std.ascii.whitespace);
        if (!std.mem.eql(u8, key, "config-version")) continue;

        const value = std.mem.trim(
            u8,
            line[separator + 1 ..],
            &std.ascii.whitespace,
        );
        version = std.fmt.parseInt(u32, value, 10) catch return .invalid;
    }

    const value = version orelse return .legacy;
    if (value == Config.current_config_version) return .current;
    if (value < Config.current_config_version) return .{ .older = value };
    return .{ .newer = value };
}

/// Returns whether a configuration key is explicitly present in the file.
pub fn containsKey(contents: []const u8, wanted: []const u8) bool {
    var found = false;
    var lines = std.mem.splitScalar(u8, contents, '\n');
    while (lines.next()) |line_raw| {
        const line = std.mem.trim(u8, line_raw, &std.ascii.whitespace);
        if (line.len == 0 or line[0] == '#') continue;

        const separator = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = std.mem.trim(u8, line[0..separator], &std.ascii.whitespace);
        if (std.mem.eql(u8, key, wanted)) found = true;
    }

    return found;
}

/// Read a GUI configuration file with a fixed size limit.
/// A missing or empty file returns null.
pub fn readFile(alloc: std.mem.Allocator, path: []const u8) !?[]u8 {
    const io = global.io();
    const file = std.Io.Dir.openFileAbsolute(io, path, .{}) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };
    defer file.close(io);

    const stat = try file.stat(io);
    if (stat.kind != .file) return error.NotAFile;
    if (stat.size == 0) return null;
    if (stat.size > max_file_size) return error.FileTooBig;
    var buffer: [4096]u8 = undefined;
    var reader = file.reader(io, &buffer);
    return reader.interface.allocRemaining(alloc, .limited(max_file_size)) catch |err| switch (err) {
        error.StreamTooLong => return error.FileTooBig,
        else => return err,
    };
}

/// Inspect a GUI configuration file. A missing or empty file returns null.
pub fn inspectFile(alloc: std.mem.Allocator, path: []const u8) !?Schema {
    const contents = try readFile(alloc, path) orelse return null;
    defer alloc.free(contents);
    return inspect(contents);
}

test "GUI schema inspection" {
    const testing = std.testing;

    try testing.expectEqual(Schema.legacy, inspect(
        \\# GUI settings created before schema markers
        \\font-size = 14
    ));
    try testing.expectEqual(Schema.current, inspect(
        \\config-version = 1
        \\font-size = 14
    ));
    try testing.expectEqualDeep(Schema{ .older = 0 }, inspect(
        \\config-version = 0
    ));
    try testing.expectEqualDeep(Schema{ .newer = 2 }, inspect(
        \\config-version = 2
    ));
    try testing.expectEqual(Schema.invalid, inspect(
        \\config-version = future
    ));
}

test "GUI schema uses the final version entry" {
    const testing = std.testing;

    try testing.expectEqualDeep(Schema{ .newer = 2 }, inspect(
        \\config-version = 1
        \\config-version = 2
    ));
}

test "GUI key detection ignores comments and partial matches" {
    const testing = std.testing;
    const contents =
        \\# font-size = 99
        \\font-family = Iosevka
        \\font-size-adjust = 2
        \\ font-size = 14
    ;

    try testing.expect(containsKey(contents, "font-size"));
    try testing.expect(containsKey(contents, "font-family"));
    try testing.expect(!containsKey(contents, "theme"));
}
