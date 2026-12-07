//! Windows terminal host DLL entrypoint. Existing Apple entrypoint is unchanged.
comptime {
    _ = @import("windows/core.zig");
}
test {
    _ = @import("windows/core.zig");
    _ = @import("windows/Input.zig");
    _ = @import("os/windows/process.zig");
    _ = @import("input/key_encode.zig");
    _ = @import("input/paste.zig");
}
