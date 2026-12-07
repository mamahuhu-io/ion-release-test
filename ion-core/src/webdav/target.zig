const std = @import("std");
const json = @import("json.zig");
const etag = @import("etag.zig");
const A = std.mem.Allocator;
pub const provider = "io.mamahuhu.ion.sync.webdav";
pub const Target = struct {
    base: []const u8,
    namespace: []const u8,
    username: []const u8,
    binding: []const u8,
    pub fn init(a: A, bytes: []const u8) !Target {
        const parsed = try json.parse(a, bytes, 256 * 1024);
        defer parsed.deinit();
        const v = parsed.value;
        try json.version(v);
        if (!std.mem.eql(u8, try json.string(v, "policy"), "canonical-v1")) return error.invalid;
        try json.keys(v, &.{ "version", "policy", "provider", "profile_id", "endpoint", "directory", "username", "namespace", "authentication" });
        try uuid(try json.string(v, "profile_id"));
        if (!std.mem.eql(u8, try json.string(v, "provider"), provider) or !std.mem.eql(u8, try json.string(v, "authentication"), "password")) return error.invalid;
        const ns = try json.string(v, "namespace");
        if (!std.mem.eql(u8, ns, "production") and !std.mem.eql(u8, ns, "development")) return error.invalid;
        const user = try json.string(v, "username");
        if (user.len == 0 or user.len > 256 or std.mem.indexOfScalar(u8, user, ':') != null) return error.invalid;
        try text(user);
        const base = blk: {
            const endpoint = try json.string(v, "endpoint");
            const directory = try json.string(v, "directory");
            if (endpoint.len > 2048 or directory.len == 0 or directory.len > 4096 or directory[0] != '/') return error.invalid;
            try path(directory);
            const parts = try splitURL(a, endpoint);
            const decoded = try decodePath(a, parts.path);
            defer a.free(decoded);
            try path(decoded);
            var out: std.ArrayList(u8) = .empty;
            errdefer out.deinit(a);
            try out.appendSlice(a, parts.origin);
            try out.append(a, '/');
            for ([_][]const u8{ decoded, directory }) |portion| {
                var it = std.mem.tokenizeScalar(u8, portion, '/');
                while (it.next()) |component| {
                    for (component) |b| {
                        if (std.ascii.isAlphanumeric(b) or std.mem.indexOfScalar(u8, "-._~", b) != null) try out.append(a, b) else {
                            try out.append(a, '%');
                            try out.append(a, "0123456789ABCDEF"[b >> 4]);
                            try out.append(a, "0123456789ABCDEF"[b & 15]);
                        }
                    }
                    try out.append(a, '/');
                }
            }
            break :blk try out.toOwnedSlice(a);
        };
        const encoded = try std.fmt.allocPrint(a, "{{\"namespace\":{s},\"url\":{s},\"username\":{s}}}", .{ try json.quote(a, ns), try json.quote(a, base), try json.quote(a, user) });
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(encoded, &digest, .{});
        return .{ .base = base, .namespace = try a.dupe(u8, ns), .username = try a.dupe(u8, user), .binding = try a.dupe(u8, &std.fmt.bytesToHex(digest, .lower)) };
    }
    pub fn revision(self: Target, a: A, tag: []const u8) ![]const u8 {
        _ = etag.validate(tag) catch return error.unsupported;
        return std.fmt.allocPrint(a, "{{\"etag\":{s},\"target\":\"{s}\",\"version\":1}}", .{ try json.quote(a, tag), self.binding });
    }
    pub fn revisionTag(self: Target, a: A, bytes: []const u8) ![]const u8 {
        const parsed = try json.parse(a, bytes, 65536);
        defer parsed.deinit();
        try json.keys(parsed.value, &.{ "etag", "target", "version" });
        try json.version(parsed.value);
        if (!std.mem.eql(u8, try json.string(parsed.value, "target"), self.binding)) return error.target_changed;
        const value = etag.validate(try json.string(parsed.value, "etag")) catch return error.unsupported;
        return a.dupe(u8, value);
    }
};
pub fn text(bytes: []const u8) !void {
    const view = std.unicode.Utf8View.init(bytes) catch return error.invalid;
    var it = view.iterator();
    while (it.nextCodepoint()) |cp| if (cp < 32 or (cp >= 127 and cp <= 159) or cp == 0x2028 or cp == 0x2029) return error.invalid;
}
fn uuid(value: []const u8) !void {
    if (value.len != 36) return error.invalid;
    var nonzero = false;
    for (value, 0..) |b, i| {
        if (i == 8 or i == 13 or i == 18 or i == 23) {
            if (b != '-') return error.invalid;
        } else {
            if (!std.ascii.isHex(b)) return error.invalid;
            nonzero = nonzero or b != '0';
        }
    }
    if (!nonzero) return error.invalid;
}
pub fn path(value: []const u8) !void {
    try text(value);
    if (std.mem.indexOfAny(u8, value, "\\%") != null or std.mem.indexOf(u8, value, "//") != null) return error.invalid;
    var parts = std.mem.splitScalar(u8, value, '/');
    while (parts.next()) |part| if (std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..")) return error.invalid;
}
pub fn decodePath(a: A, value: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    var i: usize = 0;
    while (i < value.len) : (i += 1) {
        var b = value[i];
        if (b == '%') {
            if (i + 2 >= value.len) return error.invalid;
            b = std.fmt.parseInt(u8, value[i + 1 .. i + 3], 16) catch return error.invalid;
            if (b == '/' or b == '\\' or b == '%') return error.invalid;
            i += 2;
        }
        try out.append(a, b);
    }
    try text(out.items);
    return out.toOwnedSlice(a);
}
pub const URL = struct { origin: []const u8, path: []const u8 };
pub fn splitURL(a: A, raw: []const u8) !URL {
    try text(raw);
    if (raw.len < 9 or !std.ascii.eqlIgnoreCase(raw[0..8], "https://") or std.mem.indexOfAny(u8, raw, "?#\\") != null) return error.invalid;
    const end = std.mem.indexOfScalarPos(u8, raw, 8, '/') orelse raw.len;
    const auth = raw[8..end];
    if (auth.len == 0 or std.mem.indexOfAny(u8, auth, "@%") != null) return error.invalid;
    var host: []const u8 = auth;
    var port: ?u16 = null;
    var port_text: ?[]const u8 = null;
    if (auth[0] == '[') {
        const closing = std.mem.indexOfScalar(u8, auth, ']') orelse return error.invalid;
        const address = std.Io.net.Ip6Address.parse(auth[1..closing], 0) catch return error.invalid;
        const formatted = try std.fmt.allocPrint(a, "{f}", .{address});
        host = formatted[0 .. formatted.len - 2]; // formatter appends :0
        if (closing + 1 < auth.len) {
            if (auth[closing + 1] != ':') return error.invalid;
            port_text = auth[closing + 2 ..];
        }
    } else {
        if (std.mem.indexOfScalar(u8, auth, ':')) |colon| {
            host = auth[0..colon];
            port_text = auth[colon + 1 ..];
        }
        if (host.len == 0 or host.len > 253) return error.invalid;
        for (host) |b| if (!std.ascii.isAlphanumeric(b) and b != '-' and b != '.') return error.invalid;
        if (std.mem.indexOf(u8, host, "..") != null) return error.invalid;
        const without_dot = std.mem.trimEnd(u8, host, ".");
        var numeric = true;
        var numeric_parts = std.mem.splitScalar(u8, without_dot, '.');
        while (numeric_parts.next()) |part| {
            var decimal = part.len > 0;
            for (part) |b| decimal = decimal and std.ascii.isDigit(b);
            var hex = part.len > 2 and std.ascii.eqlIgnoreCase(part[0..@min(2, part.len)], "0x");
            if (hex) for (part[2..]) |b| {
                hex = hex and std.ascii.isHex(b);
            };
            numeric = numeric and (decimal or hex);
        }
        if (numeric) {
            if (without_dot.len != host.len) return error.invalid;
            var parts4 = std.mem.splitScalar(u8, host, '.');
            var count: usize = 0;
            while (parts4.next()) |part| {
                count += 1;
                if (part.len == 0 or (part.len > 1 and part[0] == '0')) return error.invalid;
                for (part) |b| if (!std.ascii.isDigit(b)) return error.invalid;
                _ = std.fmt.parseInt(u8, part, 10) catch return error.invalid;
            }
            if (count != 4) return error.invalid;
        }
        var labels = std.mem.splitScalar(u8, without_dot, '.');
        while (labels.next()) |label| if (label.len == 0 or label.len > 63 or label[0] == '-' or label[label.len - 1] == '-') return error.invalid;
    }
    if (port_text) |p| {
        if (p.len == 0) return error.invalid;
        for (p) |b| if (!std.ascii.isDigit(b)) return error.invalid;
        port = std.fmt.parseInt(u16, p, 10) catch return error.invalid;
        if (port == 0) return error.invalid;
    }
    const lower = try std.ascii.allocLowerString(a, host);
    const origin = if (port != null and port.? != 443) try std.fmt.allocPrint(a, "https://{s}:{d}", .{ lower, port.? }) else try std.fmt.allocPrint(a, "https://{s}", .{lower});
    return .{ .origin = origin, .path = raw[end..] };
}
