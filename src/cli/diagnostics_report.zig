const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const build_config = @import("../build_config.zig");
const config = @import("../config.zig");
const global = @import("../global.zig");
const xev = global.xev;

pub const Options = struct {};

/// Export a privacy-safe Ion diagnostics report to standard output.
///
/// The report uses a strict allowlist. It does not read or include environment
/// variables, configuration values, terminal content, command history, logs,
/// hostnames, usernames, file contents, tokens, or credentials.
///
/// Redirect the output to a file when a support attachment is needed:
///
/// ```
/// ion +diagnostics-report > ion-diagnostics.txt
/// ```
pub fn run(_: Allocator) !u8 {
    var buffer: [4096]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(global.io(), &buffer);
    try writeReport(&stdout_writer.interface);
    try stdout_writer.interface.flush();
    return 0;
}

fn writeReport(writer: *std.Io.Writer) !void {
    try writer.writeAll(
        \\Ion diagnostics report
        \\report-format: 1
        \\privacy: allowlisted metadata only; no environment, configuration, terminal content, or logs
        \\
    );
    try writer.print("app-version: {s}\n", .{build_config.version_string});
    try writer.print("release-channel: {t}\n", .{build_config.release_channel});
    try writer.print("config-schema: {d}\n", .{config.current_config_version});
    try writer.print("bundle-id: {s}\n", .{build_config.bundle_id});
    try writer.print("os: {s}\n", .{@tagName(builtin.target.os.tag)});
    try writer.print("arch: {s}\n", .{@tagName(builtin.target.cpu.arch)});
    try writer.print("build-mode: {s}\n", .{@tagName(builtin.mode)});
    try writer.print("app-runtime: {s}\n", .{@tagName(build_config.app_runtime)});
    try writer.print("font-backend: {s}\n", .{@tagName(build_config.font_backend)});
    try writer.print("renderer: {s}\n", .{@tagName(build_config.renderer)});
    try writer.print("async-backend: {s}\n", .{@tagName(xev.backend)});
}

test "diagnostics report contains only allowlisted metadata" {
    const testing = std.testing;
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();

    try writeReport(&output.writer);
    const report = output.written();

    try testing.expect(std.mem.startsWith(u8, report, "Ion diagnostics report\n"));
    try testing.expect(std.mem.indexOf(u8, report, "config-schema: 1\n") != null);
    try testing.expect(std.mem.indexOf(u8, report, "bundle-id: io.mamahuhu.ion\n") != null);

    const forbidden = [_][]const u8{
        "ION_CONFIG_PATH",
        "GHOSTTY_",
        "HOME=",
        "TOKEN",
        "SECRET",
        "terminal-content:",
        "config-content:",
        "log-content:",
    };
    for (forbidden) |value| {
        try testing.expect(std.mem.indexOf(u8, report, value) == null);
    }
}
