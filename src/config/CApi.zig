const builtin = @import("builtin");
const std = @import("std");
const inputpkg = @import("../input.zig");
const global = @import("../global.zig");
const String = @import("../main_c.zig").String;

const Config = @import("Config.zig");
const c_get = @import("c_get.zig");
const edit = @import("edit.zig");
const file_load = @import("file_load.zig");
const FileFormatter = @import("formatter_file.zig").FileFormatter;
const Key = @import("key.zig").Key;
const settings = @import("settings.zig");
const SettingsDraft = @import("settings_draft.zig").Draft;

const log = std.log.scoped(.config);

/// Create a new configuration filled with the initial default values.
export fn ghostty_config_new() ?*Config {
    const result = global.alloc().create(Config) catch |err| {
        log.err("error allocating config err={}", .{err});
        return null;
    };

    result.* = Config.default(global.alloc()) catch |err| {
        log.err("error creating config err={}", .{err});
        global.alloc().destroy(result);
        return null;
    };

    return result;
}

export fn ghostty_config_free(ptr: ?*Config) void {
    if (ptr) |v| {
        v.deinit();
        global.alloc().destroy(v);
    }
}

/// Deep clone the configuration.
export fn ghostty_config_clone(self: *Config) ?*Config {
    const result = global.alloc().create(Config) catch |err| {
        log.err("error allocating config err={}", .{err});
        return null;
    };

    result.* = self.clone(global.alloc()) catch |err| {
        log.err("error cloning config err={}", .{err});
        global.alloc().destroy(result);
        return null;
    };

    return result;
}

/// Load the configuration from the CLI args.
export fn ghostty_config_load_cli_args(self: *Config) void {
    self.loadCliArgs(global.alloc()) catch |err| {
        log.err("error loading config err={}", .{err});
    };
}

/// Load the configuration from the default file locations. This
/// is usually done first. The default file locations are locations
/// such as the home directory.
export fn ghostty_config_load_default_files(self: *Config) void {
    self.loadDefaultFiles(global.alloc()) catch |err| {
        log.err("error loading config err={}", .{err});
    };
}

/// Load the configuration from a specific file path.
/// The path must be null-terminated.
export fn ghostty_config_load_file(self: *Config, path: [*:0]const u8) void {
    const path_slice = std.mem.span(path);
    self.loadFile(global.alloc(), path_slice) catch |err| {
        log.err("error loading config from file path={s} err={}", .{ path_slice, err });
    };
}

/// Load the configuration from the user-specified configuration
/// file locations in the previously loaded configuration. This will
/// recursively continue to load up to a built-in limit.
export fn ghostty_config_load_recursive_files(self: *Config) void {
    self.loadRecursiveFiles(global.alloc()) catch |err| {
        log.err("error loading config err={}", .{err});
    };
}

/// Load the optional GUI-managed configuration file.
export fn ghostty_config_load_gui_file(self: *Config) void {
    self.loadGuiFile(global.alloc()) catch |err| {
        log.err("error loading GUI config err={}", .{err});
    };
}

export fn ghostty_config_finalize(self: *Config) void {
    self.finalize() catch |err| {
        log.err("error finalizing config err={}", .{err});
    };
}

export fn ghostty_config_get(
    self: *Config,
    ptr: *anyopaque,
    key_str: [*]const u8,
    len: usize,
) bool {
    @setEvalBranchQuota(10_000);
    const key = std.meta.stringToEnum(Key, key_str[0..len]) orelse return false;
    return c_get.get(self, key, ptr);
}

/// Return the number of settings exposed to graphical clients.
export fn ghostty_config_settings_count() usize {
    return settings.descriptors.len;
}

/// Return graphical setting metadata by index.
export fn ghostty_config_get_setting(
    idx: usize,
    out: *SettingDescriptor,
) bool {
    if (idx >= settings.descriptors.len) return false;
    out.* = .from(settings.descriptors[idx]);
    return true;
}

/// Return the number of fixed options for a graphical setting.
export fn ghostty_config_setting_options_count(idx: usize) usize {
    if (idx >= settings.descriptors.len) return 0;
    return settings.descriptors[idx].options.len;
}

/// Return a fixed graphical setting option by index.
export fn ghostty_config_get_setting_option(
    setting_idx: usize,
    option_idx: usize,
    out: *StringView,
) bool {
    if (setting_idx >= settings.descriptors.len) return false;
    const options = settings.descriptors[setting_idx].options;
    if (option_idx >= options.len) return false;
    out.* = .from(options[option_idx]);
    return true;
}

/// Return canonical entries for the effective value of a graphical setting.
/// The caller must release `out` with `ghostty_string_free`.
export fn ghostty_config_get_setting_value(
    self: *Config,
    key_str: [*]const u8,
    len: usize,
    out: *String,
) bool {
    out.* = .empty;
    const key = std.meta.stringToEnum(Key, key_str[0..len]) orelse return false;
    const value = settings.formatValue(global.alloc(), self, key) catch |err| {
        log.warn("error formatting setting value key={s} err={}", .{
            key_str[0..len],
            err,
        });
        return false;
    };
    out.* = .fromSlice(value);
    return true;
}

/// Return the effective configuration as a portable config file containing
/// values that differ from defaults. The caller must release `out`.
export fn ghostty_config_format_changed(
    self: *Config,
    out: *String,
) bool {
    out.* = .empty;
    const result = formatChanged(global.alloc(), self) catch |err| {
        log.warn("error formatting effective configuration err={}", .{err});
        return false;
    };
    out.* = .fromSlice(result);
    return true;
}

fn formatChanged(alloc: std.mem.Allocator, config: *const Config) ![]u8 {
    var buf: std.Io.Writer.Allocating = .init(alloc);
    errdefer buf.deinit();
    const value: FileFormatter = .{
        .alloc = alloc,
        .config = config,
        .changed = true,
    };
    try value.format(&buf.writer);
    return buf.toOwnedSlice();
}

/// Return canonical entries for the default value of a graphical setting.
/// The caller must release `out` with `ghostty_string_free`.
export fn ghostty_config_get_setting_default_value(
    key_str: [*]const u8,
    len: usize,
    out: *String,
) bool {
    out.* = .empty;
    const key = std.meta.stringToEnum(Key, key_str[0..len]) orelse return false;
    var config = Config.default(global.alloc()) catch |err| {
        log.warn("error creating default config err={}", .{err});
        return false;
    };
    defer config.deinit();
    config.finalize() catch |err| {
        log.warn("error finalizing default config err={}", .{err});
        return false;
    };

    const value = settings.formatValue(global.alloc(), &config, key) catch |err| {
        log.warn("error formatting default setting value key={s} err={}", .{
            key_str[0..len],
            err,
        });
        return false;
    };
    out.* = .fromSlice(value);
    return true;
}

/// Return canonical entries for an explicit GUI override. False means the key
/// is not overridden or the GUI file could not be read.
export fn ghostty_config_get_gui_setting_value(
    key_str: [*]const u8,
    len: usize,
    out: *String,
) bool {
    out.* = .empty;
    const key = std.meta.stringToEnum(Key, key_str[0..len]) orelse return false;
    const path = file_load.preferredGuiFilePath(global.alloc()) catch |err| {
        log.warn("error resolving GUI configuration path err={}", .{err});
        return false;
    };
    defer global.alloc().free(path);

    const value = settings.readGuiValue(global.alloc(), path, key) catch |err| {
        log.warn("error reading GUI setting value key={s} err={}", .{
            key_str[0..len],
            err,
        });
        return false;
    } orelse return false;
    out.* = .fromSlice(value);
    return true;
}

/// Return the effective source classification for a graphical setting.
export fn ghostty_config_get_setting_source(
    self: *Config,
    key_str: [*]const u8,
    len: usize,
) c_int {
    const key = std.meta.stringToEnum(Key, key_str[0..len]) orelse return -1;
    const path = file_load.preferredGuiFilePath(global.alloc()) catch return -1;
    defer global.alloc().free(path);
    const result = settings.source(global.alloc(), self, path, key) catch |err| {
        log.warn("error determining setting source key={s} err={}", .{
            key_str[0..len],
            err,
        });
        return -1;
    };
    return @backingInt(result);
}

/// Return the preferred main configuration path without creating the file.
export fn ghostty_config_main_path() String {
    const path = file_load.preferredDefaultFilePath(global.alloc()) catch |err| {
        log.warn("error resolving main configuration path err={}", .{err});
        return .empty;
    };
    return .fromSlice(path);
}

/// Return the preferred GUI-managed configuration path without creating it.
export fn ghostty_config_gui_path() String {
    const path = file_load.preferredGuiFilePath(global.alloc()) catch |err| {
        log.warn("error resolving GUI configuration path err={}", .{err});
        return .empty;
    };
    return .fromSlice(path);
}

/// Return newline-delimited available theme names.
export fn ghostty_config_theme_names() String {
    const names = settings.themeNames(global.alloc()) catch |err| {
        log.warn("error listing themes err={}", .{err});
        return .empty;
    };
    return .fromSlice(names);
}

/// Return preview colors for a theme value.
export fn ghostty_config_theme_preview(
    theme_str: [*]const u8,
    theme_len: usize,
    scheme: c_int,
    out: *settings.ThemePreview,
) bool {
    const conditional = @import("conditional.zig");
    const theme_scheme: conditional.State.Theme = switch (scheme) {
        1 => .dark,
        else => .light,
    };
    out.* = settings.themePreview(
        global.alloc(),
        theme_str[0..theme_len],
        theme_scheme,
    ) catch |err| {
        log.warn("error loading theme preview theme={s} err={}", .{
            theme_str[0..theme_len],
            err,
        });
        return false;
    };
    return true;
}

/// Create a settings draft from the current GUI-managed configuration.
export fn ghostty_config_settings_draft_new() ?*SettingsDraft {
    const result = global.alloc().create(SettingsDraft) catch |err| {
        log.warn("error allocating settings draft err={}", .{err});
        return null;
    };
    errdefer global.alloc().destroy(result);

    const path = file_load.preferredGuiFilePath(global.alloc()) catch |err| {
        log.warn("error resolving GUI configuration path err={}", .{err});
        return null;
    };
    defer global.alloc().free(path);
    result.* = SettingsDraft.load(global.alloc(), path) catch |err| {
        log.warn("error loading settings draft err={}", .{err});
        return null;
    };
    return result;
}

export fn ghostty_config_settings_draft_free(draft: ?*SettingsDraft) void {
    const value = draft orelse return;
    value.deinit();
    global.alloc().destroy(value);
}

/// Replace one setting with canonical configuration entries.
export fn ghostty_config_settings_draft_set(
    draft: *SettingsDraft,
    key_str: [*]const u8,
    key_len: usize,
    value: [*]const u8,
    value_len: usize,
) bool {
    const key = std.meta.stringToEnum(Key, key_str[0..key_len]) orelse
        return false;
    draft.set(key, value[0..value_len]) catch |err| {
        log.warn("error setting draft value key={s} err={}", .{
            key_str[0..key_len],
            err,
        });
        return false;
    };
    return true;
}

/// Return canonical entries for a draft override.
export fn ghostty_config_settings_draft_get(
    draft: *const SettingsDraft,
    key_str: [*]const u8,
    key_len: usize,
    out: *String,
) bool {
    out.* = .empty;
    const key = std.meta.stringToEnum(Key, key_str[0..key_len]) orelse
        return false;
    const value = draft.get(key) orelse return false;
    const owned = global.alloc().dupe(u8, value) catch return false;
    out.* = .fromSlice(owned);
    return true;
}

export fn ghostty_config_settings_draft_reset(
    draft: *SettingsDraft,
    key_str: [*]const u8,
    key_len: usize,
) bool {
    const key = std.meta.stringToEnum(Key, key_str[0..key_len]) orelse
        return false;
    if (settings.find(key) == null) return false;
    _ = draft.reset(key);
    return true;
}

export fn ghostty_config_settings_draft_reset_all(
    draft: *SettingsDraft,
) void {
    draft.resetAll();
}

/// Validate a draft without writing it. Diagnostics must be released with
/// `ghostty_string_free`. The return value is the validation result.
export fn ghostty_config_settings_draft_validate(
    draft: *const SettingsDraft,
    diagnostics: *String,
) SettingsValidationResult {
    diagnostics.* = .empty;
    const result = draft.validate(global.alloc()) catch |err| {
        log.warn("error validating settings draft err={}", .{err});
        return .io_error;
    };
    diagnostics.* = .fromSlice(result.diagnostics);
    return if (result.valid) .valid else .invalid;
}

/// Validate and atomically save a settings draft.
export fn ghostty_config_settings_draft_save(
    draft: *SettingsDraft,
    diagnostics: *String,
) SettingsSaveResult {
    diagnostics.* = .empty;
    const path = file_load.preferredGuiFilePath(global.alloc()) catch |err| {
        log.warn("error resolving GUI configuration path err={}", .{err});
        return .io_error;
    };
    defer global.alloc().free(path);

    draft.save(path) catch |err| switch (err) {
        error.InvalidConfiguration => {
            const validation = draft.validate(global.alloc()) catch return .io_error;
            diagnostics.* = .fromSlice(validation.diagnostics);
            return .invalid_configuration;
        },
        error.ExternalModification => return .external_modification,
        else => {
            log.warn("error saving settings draft err={}", .{err});
            return .io_error;
        },
    };
    return .success;
}

test "format changed finalized effective configuration" {
    const testing = std.testing;
    var config = try Config.default(testing.allocator);
    defer config.deinit();
    try config.loadString(
        testing.allocator,
        "font-size = 14\n",
        "/config",
    );
    try config.finalize();

    const contents = try formatChanged(testing.allocator, &config);
    defer testing.allocator.free(contents);
    try testing.expect(
        std.mem.indexOf(u8, contents, "font-size = 14") != null,
    );
}

export fn ghostty_config_trigger(
    self: *Config,
    str: [*]const u8,
    len: usize,
) inputpkg.Binding.Trigger.C {
    return config_trigger_(self, str[0..len]) catch |err| err: {
        log.err("error finding trigger err={}", .{err});
        break :err .{};
    };
}

fn config_trigger_(
    self: *Config,
    str: []const u8,
) !inputpkg.Binding.Trigger.C {
    const action = try inputpkg.Binding.Action.parse(str);
    const trigger: inputpkg.Binding.Trigger = self.keybind.set.getTrigger(action) orelse .{};
    return trigger.cval();
}

export fn ghostty_config_diagnostics_count(self: *Config) u32 {
    return @intCast(self._diagnostics.items().len);
}

export fn ghostty_config_get_diagnostic(self: *Config, idx: u32) Diagnostic {
    const items = self._diagnostics.items();
    if (idx >= items.len) return .{};
    const message = self._diagnostics.precompute.messages.items[idx];
    return .{ .message = message.ptr };
}

export fn ghostty_config_open_path() String {
    const path = edit.openPath(global.alloc()) catch |err| {
        log.err("error opening config in editor err={}", .{err});
        return .empty;
    };

    return .fromSlice(path);
}

/// Sync with ghostty_diagnostic_s
const Diagnostic = extern struct {
    message: [*:0]const u8 = "",
};

const StringView = extern struct {
    ptr: [*]const u8,
    len: usize,

    fn from(value: []const u8) StringView {
        return .{ .ptr = value.ptr, .len = value.len };
    }
};

const SettingDescriptor = extern struct {
    key: StringView,
    title: StringView,
    description: StringView,
    category: c_int,
    value_kind: c_int,
    macos_effect: c_int,
    linux_effect: c_int,
    has_min: bool,
    has_max: bool,
    min: f64,
    max: f64,

    fn from(value: settings.Descriptor) SettingDescriptor {
        var result: SettingDescriptor = .{
            .key = .from(@tagName(value.key)),
            .title = .from(value.title),
            .description = .from(value.description),
            .category = @backingInt(value.category),
            .value_kind = @backingInt(value.value_kind),
            .macos_effect = effectInt(value.effect(.macos)),
            .linux_effect = effectInt(value.effect(.linux)),
            .has_min = false,
            .has_max = false,
            .min = 0,
            .max = 0,
        };
        switch (value.bounds) {
            .none => {},
            .unsigned_integer => |bounds| {
                result.has_min = true;
                result.min = @floatFromInt(bounds.min);
                if (bounds.max) |max| {
                    result.has_max = true;
                    result.max = @floatFromInt(max);
                }
            },
            .float => |bounds| {
                result.has_min = true;
                result.has_max = true;
                result.min = bounds.min;
                result.max = bounds.max;
            },
        }
        return result;
    }

    fn effectInt(effect: ?settings.Effect) c_int {
        return if (effect) |value| @backingInt(value) else -1;
    }
};

const SettingsSaveResult = enum(c_int) {
    success,
    invalid_configuration,
    external_modification,
    io_error,
};

const SettingsValidationResult = enum(c_int) {
    valid,
    invalid,
    io_error,
};

test "ghostty_config_get: bool" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var cfg = try Config.default(alloc);
    defer cfg.deinit();
    cfg.maximize = true;

    var out = false;
    const key = "maximize";
    try testing.expect(ghostty_config_get(&cfg, &out, key, key.len));
    try testing.expect(out);
}

test "ghostty_config_get: enum" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var cfg = try Config.default(alloc);
    defer cfg.deinit();
    cfg.@"window-theme" = .dark;

    var out: [*:0]const u8 = undefined;
    const key = "window-theme";
    try testing.expect(ghostty_config_get(&cfg, @ptrCast(&out), key, key.len));
    const str = std.mem.sliceTo(out, 0);
    try testing.expectEqualStrings("dark", str);
}

test "ghostty_config_get: optional null returns false" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var cfg = try Config.default(alloc);
    defer cfg.deinit();
    cfg.@"unfocused-split-fill" = null;

    var out: Config.Color.C = undefined;
    const key = "unfocused-split-fill";
    try testing.expect(!ghostty_config_get(&cfg, @ptrCast(&out), key, key.len));
}

test "ghostty_config_get: unknown key returns false" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var cfg = try Config.default(alloc);
    defer cfg.deinit();

    var out = false;
    const key = "not-a-real-key";
    try testing.expect(!ghostty_config_get(&cfg, &out, key, key.len));
}

test "ghostty_config_get: optional string null returns true" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var cfg = try Config.default(alloc);
    defer cfg.deinit();
    cfg.title = null;

    var out: ?[*:0]const u8 = undefined;
    const key = "title";
    try testing.expect(ghostty_config_get(&cfg, @ptrCast(&out), key, key.len));
    try testing.expect(out == null);
}

test "ghostty_config_get: float" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var cfg = try Config.default(alloc);
    defer cfg.deinit();
    cfg.@"background-opacity" = 0.42;

    var out: f64 = 0;
    const key = "background-opacity";
    try testing.expect(ghostty_config_get(&cfg, &out, key, key.len));
    try testing.expectApproxEqAbs(@as(f64, 0.42), out, 0.000001);
}

test "graphical settings C API exposes metadata and values" {
    const testing = std.testing;

    const count = ghostty_config_settings_count();
    try testing.expect(count > 0);
    var descriptor: SettingDescriptor = undefined;
    try testing.expect(ghostty_config_get_setting(0, &descriptor));
    try testing.expect(descriptor.key.len > 0);
    try testing.expect(ghostty_config_get_setting(count - 1, &descriptor));
    try testing.expect(!ghostty_config_get_setting(count, &descriptor));

    var config = try Config.default(testing.allocator);
    defer config.deinit();
    config.@"font-size" = 14;
    var value: String = .empty;
    try testing.expect(ghostty_config_get_setting_value(
        &config,
        "font-size",
        "font-size".len,
        &value,
    ));
    defer value.deinit();
    try testing.expectEqualStrings(
        "font-size = 14\n",
        value.ptr.?[0..value.len],
    );

    var default_value: String = .empty;
    try testing.expect(ghostty_config_get_setting_default_value(
        "font-size",
        "font-size".len,
        &default_value,
    ));
    defer default_value.deinit();
    try testing.expect(std.mem.startsWith(
        u8,
        default_value.ptr.?[0..default_value.len],
        "font-size = ",
    ));
}

test "graphical settings draft C API edits and validates in memory" {
    const testing = std.testing;

    var draft = SettingsDraft.init(testing.allocator);
    defer draft.deinit();
    try testing.expect(ghostty_config_settings_draft_set(
        &draft,
        "font-size",
        "font-size".len,
        "font-size = 14\n",
        "font-size = 14\n".len,
    ));

    var value: String = .empty;
    try testing.expect(ghostty_config_settings_draft_get(
        &draft,
        "font-size",
        "font-size".len,
        &value,
    ));
    defer value.deinit();
    try testing.expectEqualStrings(
        "font-size = 14\n",
        value.ptr.?[0..value.len],
    );

    var diagnostics: String = .empty;
    try testing.expectEqual(
        SettingsValidationResult.valid,
        ghostty_config_settings_draft_validate(&draft, &diagnostics),
    );
    defer diagnostics.deinit();
    try testing.expectEqual(@as(usize, 0), diagnostics.len);

    try testing.expect(ghostty_config_settings_draft_reset(
        &draft,
        "font-size",
        "font-size".len,
    ));
    try testing.expect(draft.get(.@"font-size") == null);
}

test "ghostty_config_get: struct cval conversion" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var cfg = try Config.default(alloc);
    defer cfg.deinit();
    cfg.background = .{ .r = 12, .g = 34, .b = 56 };

    var out: Config.Color.C = undefined;
    const key = "background";
    try testing.expect(ghostty_config_get(&cfg, @ptrCast(&out), key, key.len));
    try testing.expectEqual(@as(u8, 12), out.r);
    try testing.expectEqual(@as(u8, 34), out.g);
    try testing.expectEqual(@as(u8, 56), out.b);
}

test "ghostty_config_theme_preview returns default colors" {
    const testing = std.testing;

    var out: settings.ThemePreview = undefined;
    try testing.expect(ghostty_config_theme_preview(
        "",
        0,
        1,
        &out,
    ));
    try testing.expectEqual(@as(u8, 0x28), out.background.r);
    try testing.expectEqual(@as(u8, 0xFF), out.foreground.r);
}

test "ghostty_config_trigger: default keybind" {
    const testing = std.testing;

    var cfg = try Config.default(testing.allocator);
    defer cfg.deinit();

    // Default commands should be fetchable through config_trigger_
    {
        const trigger = try config_trigger_(&cfg, "open_config");
        try testing.expectEqual(.unicode, trigger.tag);
        try testing.expectEqual(@as(u32, ','), trigger.key.unicode);
    }
    {
        const trigger = try config_trigger_(&cfg, "reload_config");
        try testing.expectEqual(.unicode, trigger.tag);
        try testing.expectEqual(@as(u32, ','), trigger.key.unicode);
    }
    // Performable bindings are not tracked in the reverse map,
    // so config_trigger_ should return a default (empty) trigger.
    if (comptime builtin.target.os.tag.isDarwin()) {
        const next = try config_trigger_(&cfg, "navigate_search:next");
        try testing.expectEqual(.physical, next.tag);
        try testing.expectEqual(.unidentified, next.key.physical);

        const prev = try config_trigger_(&cfg, "navigate_search:previous");
        try testing.expectEqual(.physical, prev.tag);
        try testing.expectEqual(.unidentified, prev.key.physical);
    }
    {
        const trigger = try config_trigger_(&cfg, "adjust_selection:left");
        try testing.expectEqual(.physical, trigger.tag);
        try testing.expectEqual(.unidentified, trigger.key.physical);
    }
}
