//! Validate a non-expiring, exclusive collection write lock returned by LOCK.
const std = @import("std");
const Event = *const fn (?*anyopaque, c_int, [*]const u8, usize, ?[*]const u8, usize) callconv(.c) c_int;
extern fn ion_dav_xml_events([*]const u8, usize, ?*anyopaque, Event) c_int;

pub const request_body = "<d:lockinfo xmlns:d=\"DAV:\"><d:lockscope><d:exclusive/></d:lockscope><d:locktype><d:write/></d:locktype></d:lockinfo>";

pub fn validToken(value: []const u8) bool {
    if (value.len < 4 or value.len > 512 or value[0] != '<' or value[value.len - 1] != '>') return false;
    const uri = value[1 .. value.len - 1];
    const colon = std.mem.indexOfScalar(u8, uri, ':') orelse return false;
    if (colon == 0 or colon + 1 == uri.len or !std.ascii.isAlphabetic(uri[0])) return false;
    for (uri[0..colon]) |c| if (!std.ascii.isAlphanumeric(c) and std.mem.indexOfScalar(u8, "+-.", c) == null) return false;
    for (uri[colon + 1 ..]) |c| if (!std.ascii.isAlphanumeric(c) and std.mem.indexOfScalar(u8, "-._~:/?#[]@!$&'*+,;=%", c) == null) return false;
    return true;
}

const Tag = enum { prop, lockdiscovery, activelock, lockscope, exclusive, locktype, write, depth, timeout, locktoken, href, other };
const State = struct {
    token: []const u8,
    stack: [12]Tag = undefined,
    depth: usize = 0,
    seen: std.EnumSet(Tag) = .{},
    text: [512]u8 = undefined,
    length: usize = 0,

    fn step(self: *State, kind: c_int, bytes: []const u8, ns: []const u8) bool {
        const parent: ?Tag = if (self.depth == 0) null else self.stack[self.depth - 1];
        if (kind == 1) {
            if (self.depth == self.stack.len or parent == .depth or parent == .timeout or parent == .href) return false;
            const tag: Tag = if (std.mem.eql(u8, ns, "DAV:") and parent != .other)
                std.meta.stringToEnum(Tag, bytes) orelse .other
            else
                .other;
            const matches = switch (tag) {
                .prop => parent == null,
                .lockdiscovery => parent == .prop,
                .activelock => parent == .lockdiscovery,
                .lockscope, .locktype, .depth, .timeout, .locktoken => parent == .activelock,
                .exclusive => parent == .lockscope,
                .write => parent == .locktype,
                .href => parent == .locktoken,
                .other => parent == .activelock or parent == .other,
            };
            if (!matches or (tag != .other and self.seen.contains(tag))) return false;
            self.seen.insert(tag);
            self.stack[self.depth] = tag;
            self.depth += 1;
            if (tag == .depth or tag == .timeout or tag == .href) self.length = 0;
        } else if (kind == 2) {
            if (self.depth == 0) return false;
            const value = std.mem.trim(u8, self.text[0..self.length], " \t\r\n");
            switch (parent.?) {
                .depth => if (!std.ascii.eqlIgnoreCase(value, "infinity")) return false,
                .timeout => if (!std.ascii.eqlIgnoreCase(value, "Infinite")) return false,
                .href => if (!std.mem.eql(u8, value, self.token[1 .. self.token.len - 1])) return false,
                else => {},
            }
            self.depth -= 1;
        } else if (parent == .depth or parent == .timeout or parent == .href) {
            if (bytes.len > self.text.len - self.length) return false;
            @memcpy(self.text[self.length..][0..bytes.len], bytes);
            self.length += bytes.len;
        } else if (parent != .other and std.mem.trim(u8, bytes, " \t\r\n").len != 0) return false;
        return true;
    }
};
fn event(ctx: ?*anyopaque, kind: c_int, bytes: [*]const u8, len: usize, ns: ?[*]const u8, ns_len: usize) callconv(.c) c_int {
    const state: *State = @ptrCast(@alignCast(ctx.?));
    return if (state.step(kind, bytes[0..len], if (ns) |uri| uri[0..ns_len] else "")) 1 else 0;
}
pub fn valid(bytes: []const u8, token: []const u8) bool {
    if (!validToken(token) or !std.unicode.utf8ValidateSlice(bytes)) return false;
    var state: State = .{ .token = token };
    return ion_dav_xml_events(bytes.ptr, bytes.len, &state, event) != 0 and
        state.seen.contains(.exclusive) and state.seen.contains(.write) and
        state.seen.contains(.depth) and state.seen.contains(.timeout) and state.seen.contains(.href);
}
