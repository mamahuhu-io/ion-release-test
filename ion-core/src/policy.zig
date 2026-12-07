//! Pure product graph policy; no terminal, filesystem, credential or network access.
const std = @import("std");
const Group = struct { id: []const u8, parent: ?[]const u8 = null };
const Host = struct { alias: []const u8, jumps: []const []const u8 = &.{} };
const Document = struct { version: u32 = 1, groups: []const Group = &.{}, hosts: []const Host = &.{} };
fn validate(a: std.mem.Allocator, d: Document) !void {
    if (d.version != 1 or d.groups.len > 1000 or d.hosts.len > 20000) return error.UnsupportedModel;
    var groups: std.StringHashMapUnmanaged(usize) = .empty;
    defer groups.deinit(a);
    for (d.groups, 0..) |g, i| {
        const e = try groups.getOrPut(a, g.id);
        if (e.found_existing) return error.DuplicateGroup;
        e.value_ptr.* = i;
    }
    for (d.groups, 0..) |_, i| {
        var current = i;
        var depth: usize = 0;
        while (d.groups[current].parent) |p| {
            current = groups.get(p) orelse return error.MissingGroup;
            depth += 1;
            if (depth >= d.groups.len) return error.GroupCycle;
        }
    }
    var hosts: std.StringHashMapUnmanaged(usize) = .empty;
    defer hosts.deinit(a);
    for (d.hosts, 0..) |h, i| {
        const e = try hosts.getOrPut(a, h.alias);
        if (e.found_existing) return error.DuplicateHost;
        e.value_ptr.* = i;
    }
    const states = try a.alloc(u8, d.hosts.len);
    defer a.free(states);
    const heights = try a.alloc(u8, d.hosts.len);
    defer a.free(heights);
    @memset(states, 0);
    @memset(heights, 0);
    for (d.hosts, 0..) |_, i| _ = try walk(d, &hosts, i, states, heights, 0);
}
fn walk(d: Document, hosts: *const std.StringHashMapUnmanaged(usize), current: usize, states: []u8, heights: []u8, depth: usize) !u8 {
    if (depth > 8) return error.JumpDepth;
    if (states[current] == 1) return error.JumpCycle;
    if (states[current] == 2) return heights[current];
    states[current] = 1;
    if (d.hosts[current].jumps.len > 8) return error.JumpDepth;
    var height: u8 = 0;
    for (d.hosts[current].jumps) |alias| {
        const next = try walk(d, hosts, hosts.get(alias) orelse return error.MissingJump, states, heights, depth + 1);
        height = @max(height, next + 1);
        if (height > 8) return error.JumpDepth;
    }
    states[current] = 2;
    heights[current] = height;
    return height;
}
pub export fn ion_product_policy_version() u32 {
    return 1;
}
/// Returns 0 success, 1 invalid model, 2 invalid arguments/buffer. Error names only.
pub export fn ion_product_validate(bytes: ?[*]const u8, len: usize, message: ?[*]u8, capacity: usize, written: ?*usize) c_int {
    const size = written orelse return 2;
    size.* = 0;
    if (bytes == null or len == 0 or len > 4 * 1024 * 1024 or (message == null and capacity != 0)) return 2;
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const parsed = std.json.parseFromSlice(Document, a, bytes.?[0..len], .{}) catch return failure("InvalidModel", message, capacity, size);
    validate(a, parsed.value) catch |e| return failure(@errorName(e), message, capacity, size);
    return 0;
}
fn failure(name: []const u8, message: ?[*]u8, capacity: usize, size: *usize) c_int {
    size.* = name.len;
    if (capacity < name.len) return 2;
    if (message) |p| @memcpy(p[0..name.len], name);
    return 1;
}
test "product graph parents and jump dependencies" {
    const a = std.testing.allocator;
    try validate(a, .{ .groups = &.{ .{ .id = "a" }, .{ .id = "b", .parent = "a" } }, .hosts = &.{ .{ .alias = "jump" }, .{ .alias = "target", .jumps = &.{"jump"} } } });
    try std.testing.expectError(error.GroupCycle, validate(a, .{ .groups = &.{.{ .id = "a", .parent = "a" }} }));
    try std.testing.expectError(error.MissingGroup, validate(a, .{ .groups = &.{.{ .id = "a", .parent = "b" }} }));
    try std.testing.expectError(error.JumpCycle, validate(a, .{ .hosts = &.{ .{ .alias = "a", .jumps = &.{"b"} }, .{ .alias = "b", .jumps = &.{"a"} } } }));
    try std.testing.expectError(error.MissingJump, validate(a, .{ .hosts = &.{.{ .alias = "a", .jumps = &.{"missing"} }} }));
    try std.testing.expectError(error.DuplicateHost, validate(a, .{ .hosts = &.{ .{ .alias = "a" }, .{ .alias = "a" } } }));
    const hs = [_]Host{ .{ .alias = "0", .jumps = &.{"1"} }, .{ .alias = "1", .jumps = &.{"2"} }, .{ .alias = "2", .jumps = &.{"3"} }, .{ .alias = "3", .jumps = &.{"4"} }, .{ .alias = "4", .jumps = &.{"5"} }, .{ .alias = "5", .jumps = &.{"6"} }, .{ .alias = "6", .jumps = &.{"7"} }, .{ .alias = "7", .jumps = &.{"8"} }, .{ .alias = "8", .jumps = &.{"9"} }, .{ .alias = "9" } };
    try std.testing.expectError(error.JumpDepth, validate(a, .{ .hosts = &hs }));
}

comptime {
    _ = @import("sync.zig").ion_product_sync_merge;
    _ = @import("sync.zig").ion_product_sync_stage;
}
test {
    _ = @import("sync.zig");
}
