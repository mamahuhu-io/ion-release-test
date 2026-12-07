const std = @import("std");
const json = @import("src/webdav/json.zig");
test {
    _ = @import("webdav_value_tests.zig");
}
const Operation = @import("src/webdav/operation.zig").Operation;
const lock = @import("src/webdav/write_lock.zig");
const collection = @import("src/webdav/collection.zig");
const config = "{\"version\":1,\"policy\":\"canonical-v1\",\"profile_id\":\"79dc087b-1fa9-4ebb-a903-8a91a74d9025\",\"directory\":\"/\",\"provider\":\"io.mamahuhu.ion.sync.webdav\",\"endpoint\":\"https://dav.example.test/dav/\",\"username\":\"user\",\"namespace\":\"production\",\"authentication\":\"password\"}";

test "write percent-encodes delimiters in lock resource URLs" {
    const alloc = std.testing.allocator;
    const malformed = try std.mem.replaceOwned(u8, alloc, config, "/dav/", "/dav>/<other>/");
    defer alloc.free(malformed);
    const raw_op = try Operation.create(alloc, malformed, 3, "ciphertext", "", @splat(1), 0);
    defer raw_op.destroy();
    try std.testing.expectEqualStrings("https://dav.example.test/dav%3E/%3Cother%3E/", raw_op.target.base);
    for (raw_op.urls) |url| try std.testing.expect(std.mem.indexOfAny(u8, url, "<>") == null);
    const escaped = try std.mem.replaceOwned(u8, alloc, config, "/dav/", "/dav%3C%3E/");
    defer alloc.free(escaped);
    const op = try Operation.create(alloc, escaped, 3, "ciphertext", "", @splat(1), 0);
    defer op.destroy();
    try std.testing.expectEqualStrings("https://dav.example.test/dav%3C%3E/", op.target.base);
    for (op.urls) |url| try std.testing.expect(std.mem.indexOfAny(u8, url, "<>") == null);
}

test "production collection semantics" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const parsed = try std.json.parseFromSlice(std.json.Value, a, @embedFile("tests/webdav/collections-v1.json"), .{});
    for (parsed.value.object.get("cases").?.array.items) |row| {
        const actual = try collection.valid(a, try json.string(row, "xml"), try json.string(row, "url"));
        if (actual != row.object.get("valid").?.bool) {
            std.debug.print("XML mismatch: {s}\n", .{try json.string(row, "id")});
            return error.TestUnexpectedResult;
        }
    }
}
const Snapshot = struct { bytes: []const u8, version: usize };
// Independent in-memory conditional server, not inspection of operation phases.
fn exercise(alloc: std.mem.Allocator, move_mode: bool) !void {
    return exerciseSized(alloc, move_mode, "ciphertext");
}
fn exerciseSized(alloc: std.mem.Allocator, move_mode: bool, payload: []const u8) !void {
    const op = try Operation.create(alloc, config, 3, payload, "", @splat(1), 0);
    defer op.destroy();
    var objects: std.StringHashMapUnmanaged(Snapshot) = .empty;
    defer objects.deinit(alloc);
    var version: usize = 0;
    var now: u64 = 0;
    var locked = false;
    const token = "<opaquelocktoken:fixture>";
    while (try op.next(now)) |req| {
        if (now > 100) return error.TestUnexpectedResult;
        op.emit();
        now += 1;
        if (req.method == 1) {
            const xml = try std.fmt.allocPrint(alloc, "<d:multistatus xmlns:d=\"DAV:\"><d:response><d:href>{s}</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response></d:multistatus>", .{req.url});
            defer alloc.free(xml);
            try op.supply(now, .{ .status = 207, .body = xml });
            continue;
        }
        if (req.method == 7) {
            try std.testing.expectEqualStrings(op.urls[2], req.url);
            if (locked) {
                try op.supply(now, .{ .status = 423 });
            } else {
                locked = true;
                try op.supply(now, .{
                    .status = 200,
                    .headers = "[[\"Lock-Token\",\"<opaquelocktoken:fixture>\"]]",
                    .body = "<prop xmlns=\"DAV:\"><lockdiscovery><activelock><lockscope><exclusive/></lockscope><locktype><write/></locktype><depth>infinity</depth><timeout>Infinite</timeout><locktoken><href>opaquelocktoken:fixture</href></locktoken></activelock></lockdiscovery></prop>",
                });
            }
            continue;
        }
        if (req.method == 8) {
            try std.testing.expect(locked);
            try std.testing.expect(std.mem.indexOf(u8, req.headers, token) != null);
            locked = false;
            try op.supply(now, .{ .status = 204 });
            continue;
        }
        const old = objects.get(req.url);
        var tagbuf: [32]u8 = undefined;
        const old_tag = if (old) |s| try std.fmt.bufPrint(&tagbuf, "\"v{d}\"", .{s.version}) else "";
        const headers = try std.json.parseFromSlice(std.json.Value, alloc, req.headers, .{});
        defer headers.deinit();
        var match: ?[]const u8 = null;
        var create = false;
        var dest: ?[]const u8 = null;
        var has_lock = false;
        for (headers.value.array.items) |pair| {
            const name = pair.array.items[0].string;
            const value = pair.array.items[1].string;
            if (std.mem.eql(u8, name, "If-Match")) match = value;
            if (std.mem.eql(u8, name, "If-None-Match")) {
                try std.testing.expectEqualStrings("*", value);
                create = true;
            }
            if (std.mem.eql(u8, name, "Destination")) dest = value;
            if (std.mem.eql(u8, name, "If")) has_lock = std.mem.indexOf(u8, value, token) != null;
        }
        var status: u32 = 200;
        var body: []const u8 = "";
        var reply_version: ?usize = null;
        switch (req.method) {
            3 => {
                if (old) |s| {
                    body = s.bytes;
                    reply_version = s.version;
                } else status = 404;
            },
            4 => {
                try std.testing.expect(create != (match != null));
                if (!has_lock) {
                    try std.testing.expectEqualStrings(op.urls[4], req.url);
                    try std.testing.expect(old != null and locked);
                    status = 423;
                } else if ((create and old != null and !move_mode) or (match != null and (old == null or !std.mem.eql(u8, match.?, old_tag)))) {
                    status = 412;
                } else {
                    version += 1;
                    try objects.put(alloc, req.url, .{ .bytes = req.body, .version = version });
                    status = if (old == null) 201 else 204;
                    reply_version = version;
                }
            },
            5 => {
                try std.testing.expect(locked and has_lock);
                if (old == null) return error.TestUnexpectedResult;
                if (objects.contains(dest.?)) {
                    status = 412;
                } else {
                    // Use the core-owned URL, not the temporary parsed header.
                    var stable: ?[]const u8 = null;
                    for (op.urls) |url| if (std.mem.eql(u8, url, dest.?)) {
                        stable = url;
                        break;
                    };
                    try objects.put(alloc, stable.?, old.?);
                    _ = objects.remove(req.url);
                    status = 201;
                }
            },
            6 => {
                try std.testing.expect(locked and has_lock);
                try std.testing.expect(!std.mem.endsWith(u8, req.url, "personal-vault.enc"));
                if (old == null) status = 404 else if (match == null or !std.mem.eql(u8, match.?, old_tag)) status = 412 else {
                    _ = objects.remove(req.url);
                    status = 204;
                }
            },
            else => return error.TestUnexpectedResult,
        }
        const response_headers = if (reply_version) |v| try std.fmt.allocPrint(alloc, "[[\"ETag\",\"\\\"v{d}\\\"\"]]", .{v}) else try alloc.dupe(u8, "[]");
        defer alloc.free(response_headers);
        try op.supply(now, .{ .status = status, .headers = response_headers, .body = body });
    }
    try std.testing.expect(op.failure == null and !locked);
    try std.testing.expectEqual(@as(usize, 1), objects.count());
    try std.testing.expectEqualStrings(payload, objects.get(op.urls[3]).?.bytes);
    try std.testing.expect(!op.uncertain);
}
test "conditional save and MOVE preserve only the vault" {
    try exercise(std.testing.allocator, false);
    try exercise(std.testing.allocator, true);
}
test "allocation failures release every Zig-owned resource" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, exercise, .{false});
    try std.testing.checkAllAllocationFailures(std.testing.allocator, exercise, .{true});
}

test "32 MiB save stays inside an 80 MiB core allocator budget" {
    const bytes = try std.testing.allocator.alloc(u8, 32 * 1024 * 1024);
    defer std.testing.allocator.free(bytes);
    @memset(bytes, 65);
    const memory = try std.testing.allocator.alloc(u8, 80 * 1024 * 1024);
    defer std.testing.allocator.free(memory);
    var fixed = std.heap.FixedBufferAllocator.init(memory);
    try exerciseSized(fixed.allocator(), false, bytes);
}

test "32 MiB fetch and oversized save input stay bounded" {
    const bytes = try std.testing.allocator.alloc(u8, 32 * 1024 * 1024 + 1);
    defer std.testing.allocator.free(bytes);
    @memset(bytes, 66);
    try std.testing.expectError(error.invalid, Operation.create(std.testing.allocator, config, 3, bytes, "", @splat(1), 0));
    const memory = try std.testing.allocator.alloc(u8, 80 * 1024 * 1024);
    defer std.testing.allocator.free(memory);
    var fixed = std.heap.FixedBufferAllocator.init(memory);
    const op = try Operation.create(fixed.allocator(), config, 2, "", "", @splat(1), 0);
    defer op.destroy();
    var now: u64 = 0;
    while (try op.next(now)) |req| {
        op.emit();
        now += 1;
        if (req.method == 1) {
            const xml = try std.fmt.allocPrint(std.testing.allocator, "<d:multistatus xmlns:d=\"DAV:\"><d:response><d:href>{s}</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response></d:multistatus>", .{req.url});
            defer std.testing.allocator.free(xml);
            try op.supply(now, .{ .status = 207, .body = xml });
        } else {
            try op.supply(now, .{ .status = 200, .body = bytes[0 .. bytes.len - 1], .headers = "[[\"ETag\",\"\\\"v1\\\"\"]]" });
        }
    }
    try std.testing.expect(op.failure == null);
    try std.testing.expectEqualSlices(u8, bytes[0 .. bytes.len - 1], op.result_data);
}

test "only a matching, exclusive and infinite depth-infinity write lock is admitted" {
    const document =
        "<prop xmlns=\"DAV:\"><lockdiscovery><activelock><lockscope><exclusive/></lockscope><locktype><write/></locktype>" ++
        "<depth>infinity</depth><timeout>Infinite</timeout><locktoken><href>opaquelocktoken:test</href></locktoken></activelock></lockdiscovery></prop>";
    const token = "<opaquelocktoken:test>";
    try std.testing.expect(lock.valid(document, token));
    try std.testing.expect(!lock.valid(document, "<opaquelocktoken:other>"));
    try std.testing.expect(!lock.valid(document, "<opaquelocktoken:test> (<injected:test>)"));
    for ([_][2][]const u8{
        .{ "<exclusive/>", "<shared/>" },
        .{ ">infinity<", ">0<" },
        .{ ">Infinite<", ">Second-600<" },
        .{ "<timeout>", "<timeout>Infinite</timeout><timeout>" },
        .{ "DAV:", "urn:other" },
    }) |replacement| {
        const changed = try std.mem.replaceOwned(u8, std.testing.allocator, document, replacement[0], replacement[1]);
        defer std.testing.allocator.free(changed);
        try std.testing.expect(!lock.valid(changed, token));
    }
}
