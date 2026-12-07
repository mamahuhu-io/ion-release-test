//! Public C ABI. A host owns each handle and serializes calls to that handle.
const std = @import("std");
const Operation = @import("operation.zig").Operation;
const Bytes = extern struct {
    data: ?[*]const u8,
    length: u64,
    fn slice(self: Bytes, limit: u64) ![]const u8 {
        if (self.length > limit or (self.data == null and self.length != 0)) return error.invalid;
        return if (self.data) |p| p[0..@intCast(self.length)] else "";
    }
};
const Range = extern struct { offset: u64, length: u64 };
const Options = extern struct {
    struct_size: u32,
    abi_version: u32,
    kind: u32,
    reserved: u32,
    target_json: Bytes,
    ciphertext: Bytes,
    revision: Bytes,
    nonce: [32]u8,
    started_ms: u64,
};
const Action = extern struct {
    struct_size: u32,
    abi_version: u32,
    kind: u32,
    method: u32,
    flags: u32,
    retry_after_seconds: u32,
    request_id: u64,
    deadline_ms: u64,
    response_limit: u64,
    url: Range,
    headers_json: Range,
    body: Range,
    revision: Range,
    error_code: Range,
};
const Response = extern struct {
    struct_size: u32,
    abi_version: u32,
    status_code: u32,
    transport_error: u32,
    request_id: u64,
    now_ms: u64,
    headers_json: Bytes,
    body: Bytes,
};
comptime {
    if (@sizeOf(Options) != 104 or @sizeOf(Action) != 128 or @sizeOf(Response) != 64) @compileError("DAV ABI layout mismatch");
}
pub export fn ion_dav_abi_version() u32 {
    return 2;
}
pub export fn ion_dav_create(options: ?*const Options, output: ?*?*Operation) u32 {
    const out = output orelse return 1;
    out.* = null;
    const o = options orelse return 1;
    if (o.struct_size != @sizeOf(Options) or o.abi_version != 2) return 3;
    if (o.reserved != 0) return 1;
    const config = o.target_json.slice(256 * 1024) catch return 1;
    const data = o.ciphertext.slice(32 * 1024 * 1024) catch return 1;
    const revision = o.revision.slice(65536) catch return 1;
    out.* = Operation.create(std.heap.c_allocator, config, o.kind, data, revision, o.nonce, o.started_ms) catch |err| return if (err == error.OutOfMemory) 4 else 1;
    return 0;
}
pub export fn ion_dav_target_info(operation: ?*const Operation, storage: ?[*]u8, capacity: u64, base_length: ?*u64) u32 {
    const length = base_length orelse return 1;
    length.* = 0;
    const op = operation orelse return 1;
    if (storage == null and capacity != 0) return 1;
    const base = op.target.base;
    const binding = op.target.binding;
    length.* = base.len;
    const required = base.len + binding.len;
    if (capacity < required) return 2;
    const out = storage orelse return 1;
    @memcpy(out[0..base.len], base);
    @memcpy(out[base.len..required], binding);
    return 0;
}
fn failure(op: *Operation, err: anyerror) u32 {
    if (err == error.sequence) return 5;
    if (err == error.OutOfMemory) {
        op.abort("out_of_memory");
        return 4;
    }
    op.abort("invalid");
    return 1;
}
pub export fn ion_dav_next(operation: ?*Operation, now: u64, action: ?*Action, storage: ?[*]u8, capacity: u64, required: ?*u64) u32 {
    const count = required orelse return 1;
    count.* = 0;
    const op = operation orelse return 1;
    const out = action orelse return 1;
    if (out.struct_size != @sizeOf(Action) or out.abi_version != 2) return 3;
    if (storage == null and capacity != 0) return 1;
    const request = op.next(now) catch |err| return failure(op, err);
    var result: Action = std.mem.zeroes(Action);
    result.struct_size = @sizeOf(Action);
    result.abi_version = 2;
    var parts: [5][]const u8 = @splat("");
    if (request) |r| {
        result.kind = 1;
        result.method = r.method;
        result.request_id = op.request_id;
        result.deadline_ms = r.deadline;
        result.response_limit = r.limit;
        if (op.phase == .cleanup or op.phase == .unlock) result.flags |= 4;
        parts[0] = r.url;
        parts[1] = r.headers;
        parts[2] = r.body;
    } else if (op.failure) |code| {
        result.kind = 3;
        result.retry_after_seconds = op.retry_after;
        parts[4] = code;
    } else {
        result.kind = 2;
        parts[2] = op.result_data;
        parts[3] = op.result_revision;
    }
    if (op.present) result.flags |= 1;
    if (op.uncertain) result.flags |= 2;
    if (op.incomplete_cleanup) result.flags |= 8;
    if (request == null and (op.lock_unknown or op.lock_token != null)) result.flags |= 16;
    var ranges: [5]Range = undefined;
    for (parts, 0..) |part, i| {
        ranges[i] = .{ .offset = if (part.len == 0) 0 else count.*, .length = part.len };
        count.* = std.math.add(u64, count.*, part.len) catch return 1;
    }
    if (capacity < count.*) return 2;
    if (count.* > 0 and storage == null) return 2;
    for (parts, ranges) |part, range| if (part.len > 0) {
        @memcpy(storage.?[@intCast(range.offset)..][0..part.len], part);
    };
    result.url = ranges[0];
    result.headers_json = ranges[1];
    result.body = ranges[2];
    result.revision = ranges[3];
    result.error_code = ranges[4];
    out.* = result;
    if (request != null) op.emit();
    return 0;
}
pub export fn ion_dav_supply(operation: ?*Operation, response: ?*const Response) u32 {
    const op = operation orelse return 1;
    const r = response orelse return 1;
    if (r.struct_size != @sizeOf(Response) or r.abi_version != 2) return 3;
    if (r.request_id != op.request_id or !op.issued) return 5;
    const headers = r.headers_json.slice(65536) catch return 1;
    const body = r.body.slice(32 * 1024 * 1024) catch return 1;
    op.supply(r.now_ms, .{ .status = r.status_code, .transport = r.transport_error, .headers = headers, .body = body }) catch |err| return failure(op, err);
    return 0;
}
pub export fn ion_dav_cancel(operation: ?*Operation) u32 {
    const op = operation orelse return 1;
    op.cancel();
    return 0;
}
pub export fn ion_dav_destroy(operation: ?*Operation) void {
    if (operation) |op| op.destroy();
}
