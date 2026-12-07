const std = @import("std");
const target = @import("target.zig");
const Event = *const fn (?*anyopaque, c_int, [*]const u8, usize, ?[*]const u8, usize) callconv(.c) c_int;
extern fn ion_dav_xml_events([*]const u8, usize, ?*anyopaque, Event) c_int;
const Tag = enum { multistatus, response, href, propstat, prop, resourcetype, collection, status, other };
const State = struct {
    stack: [12]Tag = undefined,
    depth: usize = 0,
    responses: usize = 0,
    hrefs: usize = 0,
    props: usize = 0,
    statuses: usize = 0,
    collected: bool = false,
    success: bool = false,
    status_ok: bool = false,
    capture: bool = false,
    text: [65536]u8 = undefined,
    text_len: usize = 0,
    href: [24576]u8 = undefined,
    href_len: usize = 0,
    fn process(self: *State, kind: c_int, bytes: []const u8, ns: []const u8) bool {
        if (kind == 1) {
            if (!std.mem.eql(u8, ns, "DAV:") or self.depth >= 12 or self.capture) return false;
            const tag = std.meta.stringToEnum(Tag, bytes) orelse .other;
            const parent: ?Tag = if (self.depth > 0) self.stack[self.depth - 1] else null;
            if (self.depth == 0 and tag != .multistatus) return false;
            switch (tag) {
                .multistatus => if (parent != null) return false,
                .response => {
                    if (parent != .multistatus) return false;
                    self.responses += 1;
                    if (self.responses != 1) return false;
                },
                .href => {
                    if (parent != .response) return false;
                    self.hrefs += 1;
                    if (self.hrefs != 1) return false;
                    self.capture = true;
                    self.text_len = 0;
                },
                .propstat => {
                    if (parent != .response) return false;
                    self.props = 0;
                    self.statuses = 0;
                    self.collected = false;
                    self.status_ok = false;
                },
                .prop => {
                    if (parent != .propstat) return false;
                    self.props += 1;
                    if (self.props > 1) return false;
                },
                .resourcetype => if (parent != .prop) return false,
                .collection => {
                    if (parent != .resourcetype) return false;
                    self.collected = true;
                },
                .status => {
                    if (parent != .propstat) return false;
                    self.statuses += 1;
                    if (self.statuses != 1) return false;
                    self.capture = true;
                    self.text_len = 0;
                },
                .other => if (parent == .multistatus or parent == null) return false,
            }
            self.stack[self.depth] = tag;
            self.depth += 1;
        } else if (kind == 2) {
            if (self.depth == 0) return false;
            const tag = self.stack[self.depth - 1];
            if (tag == .href or tag == .status) {
                const value = std.mem.trim(u8, self.text[0..self.text_len], " \t\r\n");
                if (tag == .href) {
                    if (value.len == 0 or value.len > self.href.len) return false;
                    @memcpy(self.href[0..value.len], value);
                    self.href_len = value.len;
                } else {
                    var parts = std.mem.tokenizeAny(u8, value, " \t");
                    const version = parts.next() orelse return false;
                    const code = parts.next() orelse return false;
                    self.status_ok = (std.mem.eql(u8, version, "HTTP/1.1") or std.mem.eql(u8, version, "HTTP/1.0")) and std.mem.eql(u8, code, "200");
                }
                self.capture = false;
            }
            if (tag == .propstat) self.success = self.success or (self.collected and self.status_ok and self.props == 1);
            self.depth -= 1;
        } else if (kind == 3 and self.capture) {
            if (bytes.len > self.text.len - self.text_len) return false;
            @memcpy(self.text[self.text_len..][0..bytes.len], bytes);
            self.text_len += bytes.len;
        }
        return true;
    }
};
fn event(ctx: ?*anyopaque, kind: c_int, bytes: [*]const u8, len: usize, ns: ?[*]const u8, ns_len: usize) callconv(.c) c_int {
    const state: *State = @ptrCast(@alignCast(ctx.?));
    return if (state.process(kind, bytes[0..len], if (ns) |p| p[0..ns_len] else "")) 1 else 0;
}
pub fn valid(a: std.mem.Allocator, bytes: []const u8, url: []const u8) !bool {
    if (!std.unicode.utf8ValidateSlice(bytes)) return false;
    var state: State = .{};
    if (ion_dav_xml_events(bytes.ptr, bytes.len, &state, event) == 0 or !state.success or state.hrefs != 1 or state.responses != 1) return false;
    const href = state.href[0..state.href_len];
    const expected = target.splitURL(a, url) catch |err| {
        if (err == error.OutOfMemory) return err;
        return false;
    };
    const absolute = if (std.mem.startsWith(u8, href, "/")) try std.fmt.allocPrint(a, "{s}{s}", .{ expected.origin, href }) else if (std.mem.indexOf(u8, href, "://") != null) href else try std.fmt.allocPrint(a, "{s}{s}", .{ url, href });
    const actual = target.splitURL(a, absolute) catch |err| {
        if (err == error.OutOfMemory) return err;
        return false;
    };
    if (!std.mem.eql(u8, expected.origin, actual.origin)) return false;
    const p1 = target.decodePath(a, expected.path) catch |err| {
        if (err == error.OutOfMemory) return err;
        return false;
    };
    const p2 = target.decodePath(a, actual.path) catch |err| {
        if (err == error.OutOfMemory) return err;
        return false;
    };
    target.path(p2) catch |err| {
        if (err == error.OutOfMemory) return err;
        return false;
    };
    return std.mem.eql(u8, std.mem.trimEnd(u8, p1, "/"), std.mem.trimEnd(u8, p2, "/"));
}
