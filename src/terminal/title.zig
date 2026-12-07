const std = @import("std");

pub const Values = struct {
    terminal_title: ?[]const u8 = null,
    pwd: ?[]const u8 = null,
    directory: ?[]const u8 = null,
    tab_title: ?[]const u8 = null,
    title: ?[]const u8 = null,
    user: ?[]const u8 = null,
    host: ?[]const u8 = null,
    tty: ?[]const u8 = null,
    job: ?[]const u8 = null,
    profile: ?[]const u8 = null,
};

/// Formats a title template. A token may contain fallback fields separated by
/// `|`, for example `{terminal-title|pwd|Ion}`. The first non-empty value wins.
/// Unknown tokens are preserved verbatim so configuration mistakes remain
/// visible to the user.
pub fn format(allocator: std.mem.Allocator, template: []const u8, values: Values) ![]u8 {
    var output: std.Io.Writer.Allocating = .init(allocator);
    errdefer output.deinit();

    var i: usize = 0;
    while (i < template.len) {
        if (template[i] == '{') {
            if (i + 1 < template.len and template[i + 1] == '{') {
                try output.writer.writeByte('{');
                i += 2;
                continue;
            }

            const end = std.mem.indexOfScalarPos(u8, template, i + 1, '}') orelse {
                try output.writer.writeByte('{');
                i += 1;
                continue;
            };

            const token = template[i + 1 .. end];
            if (!writeToken(&output.writer, token, values)) {
                try output.writer.writeAll(template[i .. end + 1]);
            }
            i = end + 1;
            continue;
        }

        if (template[i] == '}' and i + 1 < template.len and template[i + 1] == '}') {
            try output.writer.writeByte('}');
            i += 2;
            continue;
        }

        try output.writer.writeByte(template[i]);
        i += 1;
    }

    return output.toOwnedSlice();
}

fn writeToken(writer: *std.Io.Writer, token: []const u8, values: Values) bool {
    var has_known_field = false;
    var known_parts = std.mem.splitScalar(u8, token, '|');
    while (known_parts.next()) |part| {
        if (isKnownField(part)) has_known_field = true;
    }
    if (!has_known_field) return false;

    var parts = std.mem.splitScalar(u8, token, '|');
    while (parts.next()) |part| {
        if (isKnownField(part)) {
            if (fieldValue(part, values)) |value| {
                if (value.len != 0) {
                    writer.writeAll(value) catch return false;
                    return true;
                }
            }
            continue;
        }

        // Once a known field has established a fallback expression, an
        // unknown part is a literal fallback such as `Ion`.
        if (part.len != 0) {
            writer.writeAll(part) catch return false;
            return true;
        }
    }

    return true;
}

fn fieldValue(name: []const u8, values: Values) ?[]const u8 {
    if (std.mem.eql(u8, name, "terminal-title")) return values.terminal_title;
    if (std.mem.eql(u8, name, "pwd")) return values.pwd;
    if (std.mem.eql(u8, name, "directory")) return values.directory orelse
        if (values.pwd) |pwd| basename(pwd) else null;
    if (std.mem.eql(u8, name, "tab-title")) return values.tab_title;
    if (std.mem.eql(u8, name, "title")) return values.title;
    if (std.mem.eql(u8, name, "user")) return values.user;
    if (std.mem.eql(u8, name, "host")) return values.host;
    if (std.mem.eql(u8, name, "tty")) return values.tty;
    if (std.mem.eql(u8, name, "job")) return values.job;
    if (std.mem.eql(u8, name, "job-name")) return if (values.job) |job| commandName(job) else null;
    if (std.mem.eql(u8, name, "profile-name")) return values.profile;
    return null;
}

fn isKnownField(name: []const u8) bool {
    return std.mem.eql(u8, name, "terminal-title") or
        std.mem.eql(u8, name, "pwd") or
        std.mem.eql(u8, name, "directory") or
        std.mem.eql(u8, name, "tab-title") or
        std.mem.eql(u8, name, "title") or
        std.mem.eql(u8, name, "user") or
        std.mem.eql(u8, name, "host") or
        std.mem.eql(u8, name, "tty") or
        std.mem.eql(u8, name, "job") or
        std.mem.eql(u8, name, "job-name") or
        std.mem.eql(u8, name, "profile-name");
}

fn basename(path: []const u8) []const u8 {
    if (path.len == 0) return path;

    var end = path.len;
    while (end > 1 and path[end - 1] == '/') end -= 1;
    if (end == 1 and path[0] == '/') return path[0..1];

    const trimmed = path[0..end];
    const start = std.mem.lastIndexOfScalar(u8, trimmed, '/') orelse return trimmed;
    return trimmed[start + 1 ..];
}

/// Returns the executable name from a decoded shell command line without
/// allocating. This intentionally keeps only the first command token so
/// titles remain compact when the command has arguments.
fn commandName(command: []const u8) []const u8 {
    var start: usize = 0;
    while (start < command.len and std.ascii.isWhitespace(command[start])) start += 1;
    if (start == command.len) return command[start..];

    var end = start;
    var quote: u8 = 0;
    while (end < command.len) : (end += 1) {
        const c = command[end];
        if (quote != 0) {
            if (c == quote) quote = 0;
            continue;
        }
        if (c == '\\' and end + 1 < command.len) {
            end += 1;
            continue;
        }
        if (c == '\'' or c == '"') {
            quote = c;
            continue;
        }
        if (std.ascii.isWhitespace(c)) break;
    }

    var token = command[start..end];
    if (token.len >= 2 and ((token[0] == '\'' and token[token.len - 1] == '\'') or
        (token[0] == '"' and token[token.len - 1] == '"'))) token = token[1 .. token.len - 1];
    return basename(token);
}

test "title format substitutes fields" {
    const result = try format(std.testing.allocator, "{terminal-title} — {pwd}", .{
        .terminal_title = "vim",
        .pwd = "/tmp",
    });
    defer std.testing.allocator.free(result);
    try std.testing.expectEqualStrings("vim — /tmp", result);
}

test "title format substitutes the directory name" {
    const result = try format(std.testing.allocator, "Ion — {directory}", .{
        .pwd = "/Users/alice/Projects/Ion/",
    });
    defer std.testing.allocator.free(result);
    try std.testing.expectEqualStrings("Ion — Ion", result);
}

test "title format keeps root directory" {
    const result = try format(std.testing.allocator, "{directory}", .{
        .pwd = "/",
    });
    defer std.testing.allocator.free(result);
    try std.testing.expectEqualStrings("/", result);
}

test "title format uses first non-empty fallback" {
    const result = try format(std.testing.allocator, "{terminal-title|pwd|Ion}", .{
        .pwd = "/tmp",
    });
    defer std.testing.allocator.free(result);
    try std.testing.expectEqualStrings("/tmp", result);
}

test "title format supports literal fallback" {
    const result = try format(std.testing.allocator, "{terminal-title|Ion}", .{});
    defer std.testing.allocator.free(result);
    try std.testing.expectEqualStrings("Ion", result);
}

test "title format replaces known empty fields" {
    const result = try format(std.testing.allocator, "before{pwd}after", .{});
    defer std.testing.allocator.free(result);
    try std.testing.expectEqualStrings("beforeafter", result);
}

test "title format preserves unknown fields" {
    const result = try format(std.testing.allocator, "{unknown} {terminal-title}", .{
        .terminal_title = "vim",
    });
    defer std.testing.allocator.free(result);
    try std.testing.expectEqualStrings("{unknown} vim", result);
}

test "title format supports escaped braces" {
    const result = try format(std.testing.allocator, "{{{title}}}", .{
        .title = "Ion",
    });
    defer std.testing.allocator.free(result);
    try std.testing.expectEqualStrings("{Ion}", result);
}

test "title format substitutes session metadata" {
    const result = try format(std.testing.allocator, "{user}@{host} ({tty})", .{
        .user = "alice",
        .host = "workstation",
        .tty = "/dev/ttys001",
    });
    defer std.testing.allocator.free(result);
    try std.testing.expectEqualStrings("alice@workstation (/dev/ttys001)", result);
}

test "title format substitutes job" {
    const result = try format(std.testing.allocator, "{job|terminal-title|Ion}", .{
        .job = "vim README.md",
        .terminal_title = "shell",
    });
    defer std.testing.allocator.free(result);
    try std.testing.expectEqualStrings("vim README.md", result);
}

test "title format substitutes the executable name" {
    const result = try format(std.testing.allocator, "Ion ({job-name|directory|Ion})", .{
        .job = "/opt/homebrew/bin/codex --full-auto",
        .pwd = "/Users/alice/Projects/Ion",
    });
    defer std.testing.allocator.free(result);
    try std.testing.expectEqualStrings("Ion (codex)", result);
}

test "title format substitutes profile name" {
    const result = try format(std.testing.allocator, "{profile-name|Ion}", .{
        .profile = "Work",
    });
    defer std.testing.allocator.free(result);
    try std.testing.expectEqualStrings("Work", result);
}
