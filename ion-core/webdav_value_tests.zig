//! Test root keeps fixture dependencies out of production modules.
const std = @import("std");
const etag = @import("src/webdav/etag.zig");
const Vector = struct { id: []const u8, value: ?[]const u8, accepted: bool };
const Fixture = struct { version: u32, cases: []const Vector };

test "WebDAV ETag compatibility vectors" {
    const fixture = try std.json.parseFromSlice(Fixture, std.testing.allocator, @embedFile("tests/webdav/etag-v1.json"), .{});
    defer fixture.deinit();
    try std.testing.expectEqual(@as(u32, 1), fixture.value.version);
    for (fixture.value.cases) |case| {
        const result = etag.validate(case.value);
        if (case.accepted) {
            const actual = result catch |err| {
                std.debug.print("unexpected rejection: {s}\n", .{case.id});
                return err;
            };
            try std.testing.expectEqualStrings(case.value.?, actual);
        } else {
            if (result) |_| {
                std.debug.print("unexpected acceptance: {s}\n", .{case.id});
                return error.TestUnexpectedResult;
            } else |err| try std.testing.expectEqual(error.Unsupported, err);
        }
    }
}

test {
    std.testing.refAllDecls(etag);
}

const target = @import("src/webdav/target.zig");
const json = @import("src/webdav/json.zig");
test "canonical target and binding vectors" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const inputs = try std.json.parseFromSlice(std.json.Value, a, @embedFile("tests/webdav/targets-v1.json"), .{});
    const policy = try std.json.parseFromSlice(std.json.Value, a, @embedFile("tests/webdav/target-policy-v1.json"), .{});
    for (inputs.value.array.items, policy.value.object.get("cases").?.array.items) |row, expected| {
        const v = row.object.get("input").?;
        const bytes = try std.fmt.allocPrint(a, "{{\"version\":1,\"policy\":\"canonical-v1\",\"provider\":{s},\"profile_id\":{s},\"endpoint\":{s},\"directory\":{s},\"username\":{s},\"namespace\":{s},\"authentication\":\"password\"}}", .{
            try json.quote(a, try json.string(v, "provider_id")), try json.quote(a, try json.string(v, "profile_id")), try json.quote(a, try json.string(v, "endpoint")), try json.quote(a, try json.string(v, "directory")), try json.quote(a, try json.string(v, "username")), try json.quote(a, try json.string(v, "namespace")),
        });
        const actual = target.Target.init(a, bytes);
        if (expected.object.get("canonical_accepted").?.bool) {
            const t = actual catch |err| {
                std.debug.print("target failed: {s}\n", .{try json.string(row, "id")});
                return err;
            };
            try std.testing.expectEqualStrings(try json.string(expected, "canonical_base"), t.base);
            try std.testing.expectEqualStrings(try json.string(expected, "canonical_binding"), t.binding);
        } else if (actual) |_| {
            std.debug.print("target unexpectedly accepted: {s}\n", .{try json.string(row, "id")});
            return error.TestUnexpectedResult;
        } else |_| {}
    }
}
test "strict bound revision corpus" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const t: target.Target = .{ .base = "", .username = "", .namespace = "", .binding = "abc" };
    const rows = try std.json.parseFromSlice(std.json.Value, a, @embedFile("tests/webdav/revisions-v1.json"), .{});
    for (rows.value.array.items) |row| {
        const text = try std.mem.replaceOwned(u8, a, try json.string(row, "json"), "$binding", "abc");
        const result = t.revisionTag(a, text);
        if (row.object.get("core_accepted").?.bool) try std.testing.expectEqualStrings("\"fixture\"", try result) else if (result) |_| return error.TestUnexpectedResult else |_| {}
    }
}

test "ambiguous numeric hosts are rejected and IPv6 has one canonical origin" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ "https://127.1/", "https://2130706433/", "https://0x7f000001/", "https://127.00.0.1/", "https://127.0.0.1./", "https://example.test../" }) |url| try std.testing.expectError(error.invalid, target.splitURL(a, url));
    const ip = try target.splitURL(a, "https://127.0.0.1:443/");
    try std.testing.expectEqualStrings("https://127.0.0.1", ip.origin);
    const ipv6 = try target.splitURL(a, "https://[2001:0DB8:0000:0000:0000:0000:0000:0001]/");
    try std.testing.expectEqualStrings("https://[2001:db8::1]", ipv6.origin);
}
