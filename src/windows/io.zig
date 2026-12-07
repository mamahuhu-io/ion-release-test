//! Synchronous I/O for the Windows DLL, which is loaded by a foreign host.
const std = @import("std");
const builtin = @import("builtin");

var threaded: std.Io.Threaded = .init_single_threaded;

pub fn get() std.Io {
    if (builtin.is_test) return std.testing.io;
    // The host and ConPTY use native threads. They do not spawn std.Io tasks.
    return threaded.io();
}
