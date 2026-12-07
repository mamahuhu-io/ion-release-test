//! Metadata for the configuration values managed by the graphical settings UI.
//!
//! This is an explicit allowlist. A field being present in Config does not make
//! it safe or suitable for graphical editing.

const std = @import("std");
const global = @import("../global.zig");
const Config = @import("Config.zig");
const formatter = @import("formatter.zig");
const gui = @import("gui.zig");
const keypkg = @import("key.zig");
const theme = @import("theme.zig");

pub const Key = keypkg.Key;

pub const Category = enum {
    general,
    appearance,
    terminal,
};

pub const Platform = enum {
    macos,
    linux,
};

pub const Effect = enum {
    live,
    new_surface,
    app_restart,
};

pub const Source = enum {
    /// The effective value is explicitly present in `config.gui`.
    gui_override,

    /// The effective value differs from the default and comes from another
    /// source such as the main config, a recursive config, CLI, or a theme.
    other_configuration,

    /// The effective value equals the current platform default. The value may
    /// still have been explicitly set to the same value elsewhere.
    default_or_equivalent,
};

pub const PlatformEffects = struct {
    macos: ?Effect = null,
    linux: ?Effect = null,

    pub fn get(self: PlatformEffects, platform: Platform) ?Effect {
        return switch (platform) {
            .macos => self.macos,
            .linux => self.linux,
        };
    }
};

pub const ValueKind = enum {
    boolean,
    optional_boolean,
    unsigned_integer,
    float,
    string_list,
    enumeration,
    flags,
    duration,
    theme,
    background_blur,
};

pub const Bounds = union(enum) {
    none,
    unsigned_integer: struct {
        min: u64,
        max: ?u64 = null,
    },
    float: struct {
        min: f64,
        max: f64,
    },
};

pub const Descriptor = struct {
    key: Key,
    category: Category,
    title: []const u8,
    description: []const u8,
    value_kind: ValueKind,
    effects: PlatformEffects,
    options: []const []const u8 = &.{},
    bounds: Bounds = .none,

    pub fn supports(self: Descriptor, platform: Platform) bool {
        return self.effects.get(platform) != null;
    }

    pub fn effect(self: Descriptor, platform: Platform) ?Effect {
        return self.effects.get(platform);
    }
};

pub const ThemePreview = extern struct {
    background: Config.Color.C,
    foreground: Config.Color.C,
    cursor_background: Config.Color.C,
    cursor_foreground: Config.Color.C,
    selection_background: Config.Color.C,
    selection_foreground: Config.Color.C,
    palette: [16]Config.Color.C,
};

const bool_options = &.{ "false", "true" };
const optional_bool_options = &.{ "default", "false", "true" };
const window_save_state_options = &.{ "default", "never", "always" };
const auto_update_options = &.{ "default", "off", "check", "download" };
const update_channel_options = &.{ "stable", "tip" };
const cursor_style_options = &.{ "block", "bar", "underline", "block_hollow" };
const window_theme_options = &.{ "auto", "system", "light", "dark", "ghostty" };
const macos_titlebar_options = &.{ "native", "transparent", "tabs", "hidden" };
const copy_on_select_options = &.{ "false", "true", "clipboard" };
const clipboard_access_options = &.{ "ask", "allow", "deny" };
const shell_integration_options = &.{ "none", "detect", "bash", "elvish", "fish", "nushell", "zsh" };
const shell_integration_feature_options = &.{ "cursor", "sudo", "title", "ssh-env", "ssh-terminfo", "path" };
const confirm_close_options = &.{ "false", "true", "always" };
const notify_on_command_finish_options = &.{ "never", "unfocused", "always" };
const notify_on_command_finish_action_options = &.{ "bell", "notify" };
const bell_feature_options = &.{ "system", "audio", "attention", "title", "border" };

const both_live: PlatformEffects = .{ .macos = .live, .linux = .live };
const both_new_surface: PlatformEffects = .{ .macos = .new_surface, .linux = .new_surface };
const both_restart: PlatformEffects = .{ .macos = .app_restart, .linux = .app_restart };
const macos_live: PlatformEffects = .{ .macos = .live };
const macos_restart: PlatformEffects = .{ .macos = .app_restart };
const macos_new_surface: PlatformEffects = .{ .macos = .new_surface };
const linux_live: PlatformEffects = .{ .linux = .live };

pub const descriptors = [_]Descriptor{
    .{
        .key = .@"initial-window",
        .category = .general,
        .title = "Initial window",
        .description = "Create an initial terminal window when Ion starts.",
        .value_kind = .boolean,
        .effects = both_restart,
        .options = bool_options,
    },
    .{
        .key = .@"quit-after-last-window-closed",
        .category = .general,
        .title = "Quit after last window closes",
        .description = "Quit Ion after its final terminal window is closed.",
        .value_kind = .boolean,
        .effects = both_live,
        .options = bool_options,
    },
    .{
        .key = .@"quit-after-last-window-closed-delay",
        .category = .general,
        .title = "Quit delay",
        .description = "Delay quitting after the last window closes.",
        .value_kind = .duration,
        .effects = linux_live,
    },
    .{
        .key = .@"window-save-state",
        .category = .general,
        .title = "Save window state",
        .description = "Control whether windows and their layout are restored.",
        .value_kind = .enumeration,
        .effects = macos_live,
        .options = window_save_state_options,
    },
    .{
        .key = .@"auto-update",
        .category = .general,
        .title = "Automatic updates",
        .description = "Control automatic update checks and downloads.",
        .value_kind = .enumeration,
        .effects = macos_live,
        .options = auto_update_options,
    },
    .{
        .key = .@"auto-update-channel",
        .category = .general,
        .title = "Update channel",
        .description = "Choose between stable and prerelease updates.",
        .value_kind = .enumeration,
        .effects = macos_restart,
        .options = update_channel_options,
    },
    .{
        .key = .@"notify-on-command-finish",
        .category = .general,
        .title = "Command completion notifications",
        .description = "Choose when Ion reports that a command has finished.",
        .value_kind = .enumeration,
        .effects = both_live,
        .options = notify_on_command_finish_options,
    },
    .{
        .key = .@"notify-on-command-finish-action",
        .category = .general,
        .title = "Command completion notification actions",
        .description = "Choose whether completion uses a bell, a system notification, or both.",
        .value_kind = .flags,
        .effects = both_live,
        .options = notify_on_command_finish_action_options,
    },
    .{
        .key = .@"notify-on-command-finish-after",
        .category = .general,
        .title = "Command completion delay",
        .description = "Only report commands that run for at least this long.",
        .value_kind = .duration,
        .effects = both_live,
    },
    .{
        .key = .@"bell-features",
        .category = .general,
        .title = "Bell features",
        .description = "Choose the effects used when a terminal rings the bell.",
        .value_kind = .flags,
        .effects = both_live,
        .options = bell_feature_options,
    },

    .{
        .key = .theme,
        .category = .appearance,
        .title = "Theme",
        .description = "Choose the terminal color theme.",
        .value_kind = .theme,
        .effects = both_live,
    },
    .{
        .key = .@"font-family",
        .category = .appearance,
        .title = "Font family",
        .description = "Choose the primary terminal font and fallback fonts.",
        .value_kind = .string_list,
        .effects = both_live,
    },
    .{
        .key = .@"font-size",
        .category = .appearance,
        .title = "Font size",
        .description = "Set the terminal font size in points.",
        .value_kind = .float,
        .effects = both_live,
        .bounds = .{ .float = .{ .min = 1, .max = 255 } },
    },
    .{
        .key = .@"background-opacity",
        .category = .appearance,
        .title = "Background opacity",
        .description = "Set the opacity of the terminal background.",
        .value_kind = .float,
        .effects = .{ .macos = .app_restart, .linux = .live },
        .bounds = .{ .float = .{ .min = 0, .max = 1 } },
    },
    .{
        .key = .@"background-blur",
        .category = .appearance,
        .title = "Background blur",
        .description = "Blur transparent terminal backgrounds when supported.",
        .value_kind = .background_blur,
        .effects = both_live,
    },
    .{
        .key = .@"cursor-style",
        .category = .appearance,
        .title = "Cursor style",
        .description = "Choose the default terminal cursor shape.",
        .value_kind = .enumeration,
        .effects = both_live,
        .options = cursor_style_options,
    },
    .{
        .key = .@"cursor-style-blink",
        .category = .appearance,
        .title = "Cursor blinking",
        .description = "Use the terminal default or explicitly control cursor blinking.",
        .value_kind = .optional_boolean,
        .effects = both_live,
        .options = optional_bool_options,
    },
    .{
        .key = .@"window-theme",
        .category = .appearance,
        .title = "Window theme",
        .description = "Choose how Ion determines light or dark window chrome.",
        .value_kind = .enumeration,
        .effects = both_live,
        .options = window_theme_options,
    },
    .{
        .key = .@"macos-titlebar-style",
        .category = .appearance,
        .title = "Titlebar style",
        .description = "Choose the titlebar used for new macOS windows.",
        .value_kind = .enumeration,
        .effects = macos_new_surface,
        .options = macos_titlebar_options,
    },

    .{
        .key = .@"scrollback-limit-bytes",
        .category = .terminal,
        .title = "Scrollback limit",
        .description = "Set the maximum scrollback memory for each new terminal.",
        .value_kind = .unsigned_integer,
        .effects = both_new_surface,
        .bounds = .{ .unsigned_integer = .{ .min = 0 } },
    },
    .{
        .key = .@"copy-on-select",
        .category = .terminal,
        .title = "Copy on select",
        .description = "Automatically copy selected terminal text.",
        .value_kind = .enumeration,
        .effects = both_live,
        .options = copy_on_select_options,
    },
    .{
        .key = .@"clipboard-read",
        .category = .terminal,
        .title = "Clipboard read access",
        .description = "Control whether terminal applications may read the clipboard.",
        .value_kind = .enumeration,
        .effects = both_live,
        .options = clipboard_access_options,
    },
    .{
        .key = .@"clipboard-write",
        .category = .terminal,
        .title = "Clipboard write access",
        .description = "Control whether terminal applications may write to the clipboard.",
        .value_kind = .enumeration,
        .effects = both_live,
        .options = clipboard_access_options,
    },
    .{
        .key = .@"clipboard-paste-protection",
        .category = .terminal,
        .title = "Paste protection",
        .description = "Confirm pastes that appear likely to execute commands.",
        .value_kind = .boolean,
        .effects = both_live,
        .options = bool_options,
    },
    .{
        .key = .@"mouse-hide-while-typing",
        .category = .terminal,
        .title = "Hide pointer while typing",
        .description = "Hide the mouse pointer when keyboard input is sent.",
        .value_kind = .boolean,
        .effects = both_live,
        .options = bool_options,
    },
    .{
        .key = .@"shell-integration",
        .category = .terminal,
        .title = "Shell integration",
        .description = "Configure automatic shell integration injection.",
        .value_kind = .enumeration,
        .effects = both_new_surface,
        .options = shell_integration_options,
    },
    .{
        .key = .@"shell-integration-features",
        .category = .terminal,
        .title = "Shell integration features",
        .description = "Choose the features enabled by shell integration.",
        .value_kind = .flags,
        .effects = both_new_surface,
        .options = shell_integration_feature_options,
    },
    .{
        .key = .@"window-inherit-working-directory",
        .category = .terminal,
        .title = "New windows inherit working directory",
        .description = "Open new windows in the current terminal working directory.",
        .value_kind = .boolean,
        .effects = both_new_surface,
        .options = bool_options,
    },
    .{
        .key = .@"tab-inherit-working-directory",
        .category = .terminal,
        .title = "New tabs inherit working directory",
        .description = "Open new tabs in the current terminal working directory.",
        .value_kind = .boolean,
        .effects = both_new_surface,
        .options = bool_options,
    },
    .{
        .key = .@"split-inherit-working-directory",
        .category = .terminal,
        .title = "New splits inherit working directory",
        .description = "Open new splits in the current terminal working directory.",
        .value_kind = .boolean,
        .effects = both_new_surface,
        .options = bool_options,
    },
    .{
        .key = .@"confirm-close-surface",
        .category = .terminal,
        .title = "Confirm before closing",
        .description = "Choose when Ion asks before closing a terminal.",
        .value_kind = .enumeration,
        .effects = both_live,
        .options = confirm_close_options,
    },
};

pub fn find(key: Key) ?*const Descriptor {
    for (&descriptors) |*descriptor| {
        if (descriptor.key == key) return descriptor;
    }

    return null;
}

/// Format a setting as one or more canonical configuration entries.
/// The caller owns the returned memory.
pub fn formatValue(
    alloc: std.mem.Allocator,
    config: *const Config,
    key: Key,
) ![]u8 {
    if (find(key) == null) return error.NotGuiSetting;

    var buffer: std.Io.Writer.Allocating = .init(alloc);
    errdefer buffer.deinit();

    switch (key) {
        inline else => |comptime_key| try formatter.formatEntry(
            keypkg.Value(comptime_key),
            @tagName(comptime_key),
            @field(config, @tagName(comptime_key)),
            &buffer.writer,
        ),
    }

    return try buffer.toOwnedSlice();
}

/// Read a GUI override and return its canonical configuration entries.
/// Null means the GUI file does not explicitly contain this key.
pub fn readGuiValue(
    alloc: std.mem.Allocator,
    path: []const u8,
    key: Key,
) !?[]u8 {
    if (find(key) == null) return error.NotGuiSetting;

    const contents = try gui.readFile(alloc, path) orelse return null;
    defer alloc.free(contents);
    if (!containsKey(contents, key)) return null;

    switch (gui.inspect(contents)) {
        .legacy, .current => {},
        .older, .newer => return error.UnsupportedSchema,
        .invalid => return error.InvalidSchema,
    }

    var config = try Config.default(alloc);
    defer config.deinit();
    try config.loadGuiFileAt(alloc, path);
    if (!config._diagnostics.empty()) return error.InvalidConfiguration;
    try config.finalize();
    if (!config._diagnostics.empty()) return error.InvalidConfiguration;
    return try formatValue(alloc, &config, key);
}

fn containsKey(contents: []const u8, key: Key) bool {
    return gui.containsKey(contents, @tagName(key)) or
        (key == .@"scrollback-limit-bytes" and gui.containsKey(contents, "scrollback-limit"));
}

pub fn source(
    alloc: std.mem.Allocator,
    config: *const Config,
    gui_path: []const u8,
    key: Key,
) !Source {
    if (find(key) == null) return error.NotGuiSetting;

    if (try gui.readFile(alloc, gui_path)) |contents| {
        defer alloc.free(contents);
        switch (gui.inspect(contents)) {
            .legacy, .current => {},
            .older, .newer => return error.UnsupportedSchema,
            .invalid => return error.InvalidSchema,
        }
        if (containsKey(contents, key)) return .gui_override;
    }

    var default_config = try Config.default(alloc);
    defer default_config.deinit();
    try default_config.finalize();
    const changed = switch (key) {
        inline else => |comptime_key| default_config.changed(
            config,
            comptime_key,
        ),
    };
    return if (changed) .other_configuration else .default_or_equivalent;
}

/// Return all available theme names, sorted and de-duplicated.
/// User themes take precedence during actual loading, but duplicate names only
/// need to appear once in a picker.
pub fn themeNames(alloc: std.mem.Allocator) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const arena_alloc = arena.allocator();

    var names: std.ArrayList([]const u8) = .empty;
    var seen: std.StringHashMap(void) = .init(arena_alloc);
    var locations: theme.LocationIterator = .{ .arena_alloc = arena_alloc };
    while (try locations.next()) |location| {
        const dir = std.Io.Dir.cwd().openDir(
            global.io(),
            location.dir,
            .{ .iterate = true },
        ) catch continue;
        defer dir.close(global.io());

        var iterator = dir.iterate();
        while (try iterator.next(global.io())) |entry| {
            if (entry.kind != .file and entry.kind != .sym_link) continue;
            if (std.mem.eql(u8, entry.name, ".DS_Store")) continue;
            const name = try arena_alloc.dupe(u8, entry.name);
            if (try seen.fetchPut(name, {}) != null) continue;
            try names.append(arena_alloc, name);
        }
    }

    std.mem.sortUnstable([]const u8, names.items, {}, struct {
        fn lessThan(_: void, lhs: []const u8, rhs: []const u8) bool {
            return std.ascii.orderIgnoreCase(lhs, rhs) == .lt;
        }
    }.lessThan);

    var output: std.Io.Writer.Allocating = .init(arena_alloc);
    var previous: ?[]const u8 = null;
    for (names.items) |name| {
        if (previous) |value| {
            if (std.ascii.eqlIgnoreCase(value, name)) continue;
        }
        try output.writer.print("{s}\n", .{name});
        previous = name;
    }
    return try alloc.dupe(u8, output.written());
}

pub fn themePreview(
    alloc: std.mem.Allocator,
    value: []const u8,
    scheme: @import("conditional.zig").State.Theme,
) !ThemePreview {
    var config = try Config.default(alloc);
    defer config.deinit();

    config._conditional_state.theme = scheme;
    if (value.len > 0) {
        var parsed: Config.Theme = undefined;
        try parsed.parseCLI(config._arena.?.allocator(), value);
        config.theme = parsed;
    }
    try config.finalize();
    if (!config._diagnostics.empty()) return error.InvalidConfiguration;

    return previewFromConfig(config);
}

fn previewFromConfig(config: Config) ThemePreview {
    const background = config.background;
    const foreground = config.foreground;
    var result: ThemePreview = .{
        .background = background.cval(),
        .foreground = foreground.cval(),
        .cursor_background = terminalColor(
            config.@"cursor-color" orelse .{ .color = foreground },
            foreground,
            background,
        ).cval(),
        .cursor_foreground = terminalColor(
            config.@"cursor-text" orelse .{ .color = background },
            foreground,
            background,
        ).cval(),
        .selection_background = terminalColor(
            config.@"selection-background" orelse .{ .color = foreground },
            foreground,
            background,
        ).cval(),
        .selection_foreground = terminalColor(
            config.@"selection-foreground" orelse .{ .color = background },
            foreground,
            background,
        ).cval(),
        .palette = undefined,
    };

    for (0..result.palette.len) |i| {
        const color_value = config.palette.value[i];
        result.palette[i] = .{
            .r = color_value.r,
            .g = color_value.g,
            .b = color_value.b,
        };
    }

    return result;
}

fn terminalColor(
    value: Config.TerminalColor,
    foreground: Config.Color,
    background: Config.Color,
) Config.Color {
    return switch (value) {
        .color => |color| color,
        .@"cell-foreground" => foreground,
        .@"cell-background" => background,
    };
}

test "settings descriptors are unique and complete" {
    const testing = std.testing;

    try testing.expectEqual(@as(usize, 31), descriptors.len);

    for (descriptors, 0..) |descriptor, i| {
        try testing.expect(descriptor.title.len > 0);
        try testing.expect(descriptor.description.len > 0);
        try testing.expect(descriptor.effects.macos != null or descriptor.effects.linux != null);
        try testing.expectEqual(&descriptors[i], find(descriptor.key).?);

        for (descriptors[i + 1 ..]) |other| {
            try testing.expect(descriptor.key != other.key);
        }
    }
}

test "settings descriptors filter platform-specific values" {
    const testing = std.testing;

    const titlebar = find(.@"macos-titlebar-style").?;
    try testing.expect(titlebar.supports(.macos));
    try testing.expect(!titlebar.supports(.linux));

    const quit_delay = find(.@"quit-after-last-window-closed-delay").?;
    try testing.expect(!quit_delay.supports(.macos));
    try testing.expect(quit_delay.supports(.linux));

    const font_size = find(.@"font-size").?;
    try testing.expect(font_size.supports(.macos));
    try testing.expect(font_size.supports(.linux));
}

test "settings descriptors expose platform-specific effects" {
    const testing = std.testing;

    const opacity = find(.@"background-opacity").?;
    try testing.expectEqual(Effect.app_restart, opacity.effect(.macos).?);
    try testing.expectEqual(Effect.live, opacity.effect(.linux).?);

    const scrollback = find(.@"scrollback-limit-bytes").?;
    try testing.expectEqual(Effect.new_surface, scrollback.effect(.macos).?);
    try testing.expectEqual(Effect.new_surface, scrollback.effect(.linux).?);
}

test "general settings effects match application lifecycle" {
    const testing = std.testing;

    const initial_window = find(.@"initial-window").?;
    try testing.expectEqual(
        Effect.app_restart,
        initial_window.effect(.macos).?,
    );

    const quit_after_close = find(.@"quit-after-last-window-closed").?;
    try testing.expectEqual(Effect.live, quit_after_close.effect(.macos).?);

    const save_state = find(.@"window-save-state").?;
    try testing.expectEqual(Effect.live, save_state.effect(.macos).?);
    try testing.expect(!save_state.supports(.linux));
}

test "terminal settings effects match surface lifecycle" {
    const testing = std.testing;

    const scrollback = find(.@"scrollback-limit-bytes").?;
    try testing.expectEqual(
        Effect.new_surface,
        scrollback.effect(.macos).?,
    );

    const shell = find(.@"shell-integration").?;
    try testing.expectEqual(Effect.new_surface, shell.effect(.macos).?);

    const close_confirmation = find(.@"confirm-close-surface").?;
    try testing.expectEqual(
        Effect.live,
        close_confirmation.effect(.macos).?,
    );
}

test "settings descriptor value kinds match Config field types" {
    const testing = std.testing;

    try testing.expectEqual(bool, keypkg.Value(.@"initial-window"));
    try testing.expectEqual(?bool, keypkg.Value(.@"cursor-style-blink"));
    try testing.expectEqual(f32, keypkg.Value(.@"font-size"));
    try testing.expectEqual(@import("limit.zig").Limit(usize, 50_000_000), keypkg.Value(.@"scrollback-limit-bytes"));
}

test "settings values use canonical configuration formatting" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var config = try Config.default(alloc);
    defer config.deinit();
    config.@"font-size" = 14;

    const value = try formatValue(alloc, &config, .@"font-size");
    defer alloc.free(value);
    try testing.expectEqualStrings("font-size = 14\n", value);
}

test "settings read explicit GUI values only" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{
        .sub_path = "config.gui",
        .data = "config-version = 1\nfont-size = 14\n",
    });
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", alloc);
    defer alloc.free(root);
    const path = try std.fs.path.join(alloc, &.{ root, "config.gui" });
    defer alloc.free(path);

    const font_size = (try readGuiValue(alloc, path, .@"font-size")).?;
    defer alloc.free(font_size);
    try testing.expectEqualStrings("font-size = 14\n", font_size);
    try testing.expect((try readGuiValue(alloc, path, .theme)) == null);
}

test "settings source uses stable three-level model" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", alloc);
    defer alloc.free(root);
    const path = try std.fs.path.join(alloc, &.{ root, "config.gui" });
    defer alloc.free(path);

    var config = try Config.default(alloc);
    defer config.deinit();
    try config.finalize();
    try testing.expectEqual(
        Source.default_or_equivalent,
        try source(alloc, &config, path, .@"font-size"),
    );

    config.@"font-size" += 1;
    try testing.expectEqual(
        Source.other_configuration,
        try source(alloc, &config, path, .@"font-size"),
    );

    try tmp.dir.writeFile(testing.io, .{
        .sub_path = "config.gui",
        .data = "config-version = 1\nfont-size = 14\n",
    });
    try testing.expectEqual(
        Source.gui_override,
        try source(alloc, &config, path, .@"font-size"),
    );
}

test "settings theme names are sorted and unique" {
    const testing = std.testing;
    const names = try themeNames(testing.allocator);
    defer testing.allocator.free(names);

    var previous: ?[]const u8 = null;
    var lines = std.mem.tokenizeScalar(u8, names, '\n');
    while (lines.next()) |name| {
        if (previous) |value| {
            try testing.expect(std.ascii.orderIgnoreCase(value, name) == .lt);
        }
        previous = name;
    }
}

test "settings theme preview returns default colors" {
    const testing = std.testing;

    const preview = try themePreview(testing.allocator, "", .dark);
    try testing.expectEqual(@as(u8, 0x28), preview.background.r);
    try testing.expectEqual(@as(u8, 0x2C), preview.background.g);
    try testing.expectEqual(@as(u8, 0x34), preview.background.b);
    try testing.expectEqual(@as(u8, 0xFF), preview.foreground.r);
    try testing.expectEqual(@as(u8, 0xFF), preview.foreground.g);
    try testing.expectEqual(@as(u8, 0xFF), preview.foreground.b);
    try testing.expectEqual(preview.foreground, preview.cursor_background);
    try testing.expectEqual(preview.background, preview.cursor_foreground);
}
