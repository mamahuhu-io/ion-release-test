//! Short-lived, randomly named handshake shared only by the host and launcher.
const std = @import("std");
const w = std.os.windows;
extern "kernel32" fn CreateFileMappingW(w.HANDLE, ?*const w.SECURITY_ATTRIBUTES, u32, u32, u32, [*:0]const u16) callconv(.winapi) ?w.HANDLE;
extern "kernel32" fn OpenFileMappingW(u32, w.BOOL, [*:0]const u16) callconv(.winapi) ?w.HANDLE;
extern "kernel32" fn MapViewOfFile(w.HANDLE, u32, u32, u32, usize) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn UnmapViewOfFile(*const anyopaque) callconv(.winapi) w.BOOL;
pub const pending = std.math.maxInt(u32);
pub const Status = struct {
    handle: w.HANDLE,
    value: *u32,
    pub fn open(name: [:0]const u16, create: bool) !Status {
        const h = (if (create) CreateFileMappingW(w.INVALID_HANDLE_VALUE, null, 4, 0, 4, name) else OpenFileMappingW(2, w.BOOL.fromBool(false), name)) orelse return error.LaunchHandshake;
        errdefer w.CloseHandle(h);
        const ptr = MapViewOfFile(h, 2, 0, 0, 4) orelse return error.LaunchHandshake;
        const self: Status = .{ .handle = h, .value = @ptrCast(@alignCast(ptr)) };
        if (create) self.set(pending);
        return self;
    }
    pub fn set(self: Status, code: u32) void {
        @atomicStore(u32, self.value, code, .release);
    }
    pub fn get(self: Status) u32 {
        return @atomicLoad(u32, self.value, .acquire);
    }
    pub fn deinit(self: Status) void {
        _ = UnmapViewOfFile(self.value);
        w.CloseHandle(self.handle);
    }
};
