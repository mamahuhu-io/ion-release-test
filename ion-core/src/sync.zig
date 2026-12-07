//! Sync revision decisions only. No plaintext bodies, passwords, IO or crypto.
//! Platform codecs supply UUIDs and SHA-256 body fingerprints and apply decisions.
const std = @import("std");
const Entry = struct { revision: []const u8, body: ?[]const u8 = null, previous: ?[]const u8 = null };
const Row = struct {
    id: []const u8,
    base: ?Entry = null,
    local: ?Entry = null,
    remote: ?Entry = null,
    pending: ?Entry = null,
    body: ?[]const u8 = null,
    choice: ?bool = null,
};
const Request = struct { version: u32, entries: []const Row };
const Side = enum { base, pending, fresh, local, remote, conflict };
const Decision = struct { id: []const u8, side: Side };
fn text(a: ?[]const u8, b: ?[]const u8) bool {
    if (a) |lhs| return if (b) |rhs| std.mem.eql(u8, lhs, rhs) else false;
    return b == null;
}
fn equal(a: ?Entry, b: ?Entry) bool {
    if (a) |lhs| return if (b) |rhs| std.mem.eql(u8, lhs.revision, rhs.revision) and text(lhs.body, rhs.body) and text(lhs.previous, rhs.previous) else false;
    return b == null;
}
fn body(e: ?Entry) ?[]const u8 {
    return if (e) |v| v.body else null;
}
fn merge(row: Row) Side {
    const ancestor = if (row.remote != null and equal(row.pending, row.remote)) row.remote else row.base;
    if (equal(row.local, row.remote) or equal(row.local, ancestor)) return .remote;
    if (equal(row.remote, ancestor) or text(body(row.local), body(row.remote))) return .local;
    if (row.choice) |keep| return if (keep) .local else .remote;
    return .conflict;
}
fn stage(row: Row) Side {
    if (text(body(row.base), row.body)) return .base;
    if (row.pending != null and text(body(row.pending), row.body)) return .pending;
    return .fresh;
}
fn uuid(s: []const u8) bool {
    if (s.len != 36) return false;
    for (s, 0..) |c, i| {
        if (i == 8 or i == 13 or i == 18 or i == 23) {
            if (c != '-') return false;
        } else if (!std.ascii.isHex(c)) return false;
    }
    return true;
}
fn digest(s: ?[]const u8) bool {
    if (s) |v| {
        if (v.len != 64) return false;
        for (v) |c| if (!std.ascii.isHex(c)) return false;
    }
    return true;
}
fn validate(a: std.mem.Allocator, req: Request) !void {
    if (req.version != 1 or req.entries.len > 50000) return error.InvalidSync;
    var ids: std.StringHashMapUnmanaged(void) = .empty;
    defer ids.deinit(a);
    for (req.entries) |r| {
        const prefix: usize = if (std.mem.startsWith(u8, r.id, "host:")) 5 else if (std.mem.startsWith(u8, r.id, "group:")) 6 else return error.InvalidSync;
        if (!uuid(r.id[prefix..]) or !digest(r.body)) return error.InvalidSync;
        const found = try ids.getOrPut(a, r.id);
        if (found.found_existing) return error.InvalidSync;
        for ([_]?Entry{ r.base, r.local, r.remote, r.pending }) |e| if (e) |entry| {
            if (!uuid(entry.revision) or !digest(entry.body) or !digest(entry.previous)) return error.InvalidSync;
        };
    }
}
fn execute(bytes: ?[*]const u8, len: usize, output: ?[*]u8, capacity: usize, written: ?*usize, staging: bool) c_int {
    const count = written orelse return 2;
    count.* = 0;
    if (bytes == null or len == 0 or len > 64 * 1024 * 1024 or (output == null and capacity != 0)) return 2;
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const parsed = std.json.parseFromSlice(Request, a, bytes.?[0..len], .{ .duplicate_field_behavior = .@"error" }) catch return 1;
    validate(a, parsed.value) catch return 1;
    const decisions = a.alloc(Decision, parsed.value.entries.len) catch return 1;
    for (parsed.value.entries, 0..) |r, i| decisions[i] = .{ .id = r.id, .side = if (staging) stage(r) else merge(r) };
    const result = std.json.Stringify.valueAlloc(a, .{ .version = @as(u32, 1), .decisions = decisions }, .{}) catch return 1;
    count.* = result.len;
    if (capacity < result.len) return 2;
    if (output) |p| @memcpy(p[0..result.len], result);
    return 0;
}
pub export fn ion_product_sync_merge(bytes: ?[*]const u8, len: usize, output: ?[*]u8, capacity: usize, written: ?*usize) c_int {
    return execute(bytes, len, output, capacity, written, false);
}
pub export fn ion_product_sync_stage(bytes: ?[*]const u8, len: usize, output: ?[*]u8, capacity: usize, written: ?*usize) c_int {
    return execute(bytes, len, output, capacity, written, true);
}
test "sync pending ancestor and explicit delete choices" {
    const hash = "0000000000000000000000000000000000000000000000000000000000000000";
    const a: Entry = .{ .revision = "AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA", .body = hash };
    const b: Entry = .{ .revision = "BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB", .body = null, .previous = hash };
    const c: Entry = .{ .revision = "CCCCCCCC-CCCC-4CCC-8CCC-CCCCCCCCCCCC", .body = hash };
    try std.testing.expectEqual(Side.conflict, merge(.{ .id = "", .base = a, .local = b, .remote = c }));
    try std.testing.expectEqual(Side.local, merge(.{ .id = "", .local = b, .remote = a, .pending = a }));
    try std.testing.expectEqual(Side.remote, merge(.{ .id = "", .base = a, .local = b, .remote = c, .choice = false }));
    try std.testing.expectEqual(Side.pending, stage(.{ .id = "", .base = a, .body = null, .pending = b }));
    try std.testing.expectEqual(Side.base, stage(.{ .id = "", .base = a, .body = hash }));
    try std.testing.expectEqual(Side.fresh, stage(.{ .id = "", .base = a, .body = null }));
}
test "sync ABI rejects malformed input and reports short buffer" {
    const input = "{\"version\":1,\"entries\":[]}";
    var size: usize = 999;
    try std.testing.expectEqual(@as(c_int, 2), ion_product_sync_merge(input.ptr, input.len, null, 0, &size));
    try std.testing.expect(size > 0);
    var out: [128]u8 = undefined;
    try std.testing.expectEqual(@as(c_int, 0), ion_product_sync_merge(input.ptr, input.len, &out, out.len, &size));
    const bad = "{\"version\":2,\"entries\":[]}";
    try std.testing.expectEqual(@as(c_int, 1), ion_product_sync_merge(bad.ptr, bad.len, &out, out.len, &size));
    const duplicate = "{\"version\":1,\"version\":1,\"entries\":[]}";
    try std.testing.expectEqual(@as(c_int, 1), ion_product_sync_merge(duplicate.ptr, duplicate.len, &out, out.len, &size));
    try std.testing.expectEqual(@as(c_int, 2), ion_product_sync_stage(null, 1, &out, out.len, &size));
}
