const builtin = @import("builtin");
const std = @import("std");
const product = @import("../../../product.zig");

pub const base_application_id = product.gtk_id;
pub const application_id = applicationId(builtin.mode);
pub const resource_path = product.gtk_object_path;

pub const object_path = if (isDebug(builtin.mode))
    resource_path ++ "/Debug"
else
    resource_path;

pub fn applicationId(mode: std.builtin.OptimizeMode) [:0]const u8 {
    return if (isDebug(mode)) base_application_id ++ ".Debug" else base_application_id;
}

pub fn displayName(mode: std.builtin.OptimizeMode) []const u8 {
    return if (isDebug(mode)) product.name ++ " (Debug)" else product.name;
}

fn isDebug(mode: std.builtin.OptimizeMode) bool {
    return switch (mode) {
        .debug, .safe => true,
        .fast, .small => false,
    };
}
