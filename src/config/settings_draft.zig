//! In-memory edits for the GUI-managed configuration.

const std = @import("std");
const global = @import("../global.zig");
const builtin = @import("builtin");
const Config = @import("Config.zig");
const gui = @import("gui.zig");
const settings = @import("settings.zig");

const Allocator = std.mem.Allocator;
const Key = settings.Key;

pub const Draft = struct {
    alloc: Allocator,
    entries: std.AutoHashMapUnmanaged(Key, []u8) = .empty,
    baseline: Revision = .missing,

    pub fn init(alloc: Allocator) Draft {
        return .{ .alloc = alloc };
    }

    pub fn load(alloc: Allocator, path: []const u8) !Draft {
        var draft = init(alloc);
        errdefer draft.deinit();

        var state = try FileState.read(alloc, path);
        defer state.deinit(alloc);
        draft.baseline = state.revision;
        const contents = state.contents orelse return draft;
        switch (gui.inspect(contents)) {
            .legacy, .current => {},
            .older, .newer => return error.UnsupportedSchema,
            .invalid => return error.InvalidSchema,
        }

        var lines = std.mem.splitScalar(u8, contents, '\n');
        while (lines.next()) |line_raw| {
            const line = std.mem.trim(u8, line_raw, &std.ascii.whitespace);
            if (line.len == 0 or line[0] == '#') continue;

            const separator = std.mem.indexOfScalar(u8, line, '=') orelse continue;
            const key_text = std.mem.trim(
                u8,
                line[0..separator],
                &std.ascii.whitespace,
            );
            if (std.mem.eql(u8, key_text, "scrollback-limit")) {
                const canonical = try std.fmt.allocPrint(alloc, "scrollback-limit-bytes {s}", .{line[separator..]});
                defer alloc.free(canonical);
                try draft.appendEntry(.@"scrollback-limit-bytes", canonical);
                continue;
            }
            const key = std.meta.stringToEnum(Key, key_text) orelse continue;
            if (settings.find(key) == null) continue;
            try draft.appendEntry(key, line);
        }

        return draft;
    }

    pub fn deinit(self: *Draft) void {
        var iterator = self.entries.valueIterator();
        while (iterator.next()) |value| self.alloc.free(value.*);
        self.entries.deinit(self.alloc);
        self.* = undefined;
    }

    /// Replace a key with one or more canonical configuration entries.
    /// Every non-empty entry must use the requested key.
    pub fn set(self: *Draft, key: Key, entries: []const u8) !void {
        if (settings.find(key) == null) return error.NotGuiSetting;

        var normalized: std.Io.Writer.Allocating = .init(self.alloc);
        errdefer normalized.deinit();
        var count: usize = 0;
        var lines = std.mem.splitScalar(u8, entries, '\n');
        while (lines.next()) |line_raw| {
            const line = std.mem.trim(u8, line_raw, &std.ascii.whitespace);
            if (line.len == 0) continue;
            if (line[0] == '#') return error.CommentsNotAllowed;

            const separator = std.mem.indexOfScalar(u8, line, '=') orelse
                return error.InvalidEntry;
            const entry_key = std.mem.trim(
                u8,
                line[0..separator],
                &std.ascii.whitespace,
            );
            if (!std.mem.eql(u8, entry_key, @tagName(key)))
                return error.MismatchedKey;

            try normalized.writer.print("{s}\n", .{line});
            count += 1;
        }
        if (count == 0) return error.EmptyValue;

        const owned = try normalized.toOwnedSlice();
        errdefer self.alloc.free(owned);
        if (try self.entries.fetchPut(self.alloc, key, owned)) |old| {
            self.alloc.free(old.value);
        }
    }

    pub fn reset(self: *Draft, key: Key) bool {
        const removed = self.entries.fetchRemove(key) orelse return false;
        self.alloc.free(removed.value);
        return true;
    }

    pub fn resetAll(self: *Draft) void {
        var iterator = self.entries.valueIterator();
        while (iterator.next()) |value| self.alloc.free(value.*);
        self.entries.clearRetainingCapacity();
    }

    pub fn get(self: *const Draft, key: Key) ?[]const u8 {
        return self.entries.get(key);
    }

    /// Render a complete candidate `config.gui`.
    pub fn render(self: *const Draft, alloc: Allocator) ![]u8 {
        var output: std.Io.Writer.Allocating = .init(alloc);
        errdefer output.deinit();
        try output.writer.print(
            "# This file is managed by Ion's graphical settings.\n" ++
                "# Manual changes may be replaced.\n" ++
                "config-version = {d}\n",
            .{Config.current_config_version},
        );

        for (settings.descriptors) |descriptor| {
            const value = self.entries.get(descriptor.key) orelse continue;
            try output.writer.print("\n{s}", .{value});
        }

        return try output.toOwnedSlice();
    }

    /// Validate the complete candidate configuration without writing it.
    /// The returned diagnostics string is always owned by the caller.
    pub fn validate(self: *const Draft, alloc: Allocator) !Validation {
        const candidate = try self.render(alloc);
        defer alloc.free(candidate);

        var config = try Config.default(alloc);
        defer config.deinit();
        try config.loadString(alloc, candidate, "/config.gui");
        try config.finalize();

        var diagnostics: std.Io.Writer.Allocating = .init(alloc);
        errdefer diagnostics.deinit();
        for (config._diagnostics.items()) |diagnostic| {
            try diagnostic.format(&diagnostics.writer);
            try diagnostics.writer.writeByte('\n');
        }

        return .{
            .valid = config._diagnostics.empty(),
            .diagnostics = try diagnostics.toOwnedSlice(),
        };
    }

    /// Validate and atomically save the draft. If the file changed since the
    /// draft was loaded, no write is attempted.
    pub fn save(self: *Draft, path: []const u8) !void {
        var validation = try self.validate(self.alloc);
        defer validation.deinit(self.alloc);
        if (!validation.valid) return error.InvalidConfiguration;

        const candidate = try self.render(self.alloc);
        defer self.alloc.free(candidate);

        const dir_path = std.fs.path.dirname(path) orelse
            return error.InvalidConfigPath;
        const io = global.io();
        const dir = try std.Io.Dir.cwd().createDirPathOpen(io, dir_path, .{});
        defer dir.close(io);
        const basename = std.fs.path.basename(path);

        // Capture the current file and compare it to the version loaded into
        // this draft before preparing any replacement.
        var current = try FileState.read(self.alloc, path);
        defer current.deinit(self.alloc);
        if (!Revision.eql(self.baseline, current.revision))
            return error.ExternalModification;

        var atomic_file = try createPrivateFile(dir, io, basename);
        defer atomic_file.deinit(io);
        try writePrivateFile(atomic_file.file, io, candidate);

        // Check again after the temporary file is durable, minimizing the
        // window in which an external editor could be overwritten.
        var latest = try FileState.read(self.alloc, path);
        defer latest.deinit(self.alloc);
        if (!Revision.eql(self.baseline, latest.revision))
            return error.ExternalModification;

        // Keep an atomic backup only after the final conflict check, so a
        // rejected save does not modify either the config or its backup.
        if (current.contents) |contents| {
            const backup_name = try std.fmt.allocPrint(
                self.alloc,
                "{s}.bak",
                .{basename},
            );
            defer self.alloc.free(backup_name);
            try atomicWrite(dir, io, backup_name, contents);
        }

        try atomic_file.replace(io);
        try syncDirectory(dir);
        self.baseline = Revision.fromContents(candidate);
    }

    fn appendEntry(self: *Draft, key: Key, line: []const u8) !void {
        const old = self.entries.get(key) orelse "";
        const value = try std.fmt.allocPrint(
            self.alloc,
            "{s}{s}\n",
            .{ old, line },
        );
        errdefer self.alloc.free(value);

        if (try self.entries.fetchPut(self.alloc, key, value)) |previous| {
            self.alloc.free(previous.value);
        }
    }
};

const Revision = union(enum) {
    missing,
    present: [32]u8,

    fn fromContents(contents: []const u8) Revision {
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(contents, &digest, .{});
        return .{ .present = digest };
    }

    fn eql(a: Revision, b: Revision) bool {
        return switch (a) {
            .missing => switch (b) {
                .missing => true,
                .present => false,
            },
            .present => |digest| switch (b) {
                .missing => false,
                .present => |other| std.mem.eql(u8, &digest, &other),
            },
        };
    }
};

const FileState = struct {
    revision: Revision,
    contents: ?[]u8,

    fn read(alloc: Allocator, path: []const u8) !FileState {
        const io = global.io();
        const file = std.Io.Dir.openFileAbsolute(io, path, .{}) catch |err| switch (err) {
            error.FileNotFound => return .{
                .revision = .missing,
                .contents = null,
            },
            else => return err,
        };
        defer file.close(io);

        const stat = try file.stat(io);
        if (stat.kind != .file) return error.NotAFile;
        if (stat.size > gui.max_file_size) return error.FileTooBig;
        var buffer: [4096]u8 = undefined;
        var reader = file.reader(io, &buffer);
        const contents = reader.interface.allocRemaining(alloc, .limited(gui.max_file_size)) catch |err| switch (err) {
            error.StreamTooLong => return error.FileTooBig,
            else => return err,
        };
        return .{
            .revision = Revision.fromContents(contents),
            .contents = contents,
        };
    }

    fn deinit(self: *FileState, alloc: Allocator) void {
        if (self.contents) |contents| alloc.free(contents);
        self.* = undefined;
    }
};

fn createPrivateFile(dir: std.Io.Dir, io: std.Io, basename: []const u8) !std.Io.File.Atomic {
    return dir.createFileAtomic(io, basename, .{
        .permissions = if (std.Io.File.Permissions.has_executable_bit and builtin.target.os.tag != .windows)
            .fromMode(0o600)
        else
            .default_file,
        .replace = true,
    });
}

fn writePrivateFile(file: std.Io.File, io: std.Io, contents: []const u8) !void {
    var buffer: [4096]u8 = undefined;
    var writer = file.writer(io, &buffer);
    try writer.interface.writeAll(contents);
    try writer.flush();
    try file.sync(io);
}

fn syncDirectory(dir: std.Io.Dir) !void {
    if (comptime builtin.target.os.tag == .windows) return;
    while (true) switch (std.c.errno(std.c.fsync(dir.handle))) {
        .SUCCESS => return,
        .INTR => continue,
        else => return error.ConfigDirectorySyncFailed,
    };
}

fn atomicWrite(dir: std.Io.Dir, io: std.Io, basename: []const u8, contents: []const u8) !void {
    var atomic_file = try createPrivateFile(dir, io, basename);
    defer atomic_file.deinit(io);
    try writePrivateFile(atomic_file.file, io, contents);
    try atomic_file.replace(io);
    try syncDirectory(dir);
}

pub const Validation = struct {
    valid: bool,
    diagnostics: []u8,

    pub fn deinit(self: *Validation, alloc: Allocator) void {
        alloc.free(self.diagnostics);
        self.* = undefined;
    }
};

test "settings draft set reset and render" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var draft = Draft.init(alloc);
    defer draft.deinit();
    try draft.set(.@"font-size", "font-size = 14\n");
    try draft.set(.@"copy-on-select", "copy-on-select = false\n");

    const rendered = try draft.render(alloc);
    defer alloc.free(rendered);
    try testing.expect(std.mem.startsWith(
        u8,
        rendered,
        "# This file is managed by Ion",
    ));
    try testing.expect(std.mem.indexOf(u8, rendered, "config-version = 1") != null);
    try testing.expect(std.mem.indexOf(u8, rendered, "font-size = 14") != null);

    try testing.expect(draft.reset(.@"font-size"));
    try testing.expect(draft.get(.@"font-size") == null);
    draft.resetAll();
    try testing.expectEqual(@as(usize, 0), draft.entries.count());
}

test "settings draft rejects mismatched keys" {
    const testing = std.testing;
    var draft = Draft.init(testing.allocator);
    defer draft.deinit();

    try testing.expectError(
        error.MismatchedKey,
        draft.set(.@"font-size", "theme = dark\n"),
    );
}

test "settings draft validates without writing" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var draft = Draft.init(alloc);
    defer draft.deinit();
    try draft.set(.@"font-size", "font-size = invalid\n");

    var validation = try draft.validate(alloc);
    defer validation.deinit(alloc);
    try testing.expect(!validation.valid);
    try testing.expect(validation.diagnostics.len > 0);
    try testing.expect(
        std.mem.indexOf(u8, validation.diagnostics, ":font-size: ") != null,
    );
}

test "settings draft loads allowlisted GUI entries" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{
        .sub_path = "config.gui",
        .data =
        \\config-version = 1
        \\font-size = 14
        \\scrollback-limit = 12000
        \\font-family = Iosevka
        \\font-family = Symbols Nerd Font
        \\keybind = ctrl+x=close_surface
        ,
    });
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", alloc);
    defer alloc.free(root);
    const path = try std.fs.path.join(alloc, &.{ root, "config.gui" });
    defer alloc.free(path);

    var draft = try Draft.load(alloc, path);
    defer draft.deinit();
    try testing.expectEqualStrings(
        "font-family = Iosevka\nfont-family = Symbols Nerd Font\n",
        draft.get(.@"font-family").?,
    );
    try testing.expectEqualStrings("scrollback-limit-bytes = 12000\n", draft.get(.@"scrollback-limit-bytes").?);
    try testing.expect(draft.get(.keybind) == null);
}

test "settings draft atomically saves and creates backup" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", alloc);
    defer alloc.free(root);
    const path = try std.fs.path.join(alloc, &.{ root, "config.gui" });
    defer alloc.free(path);

    var draft = try Draft.load(alloc, path);
    defer draft.deinit();
    try draft.set(.@"font-size", "font-size = 14\n");
    try draft.save(path);

    const first = try tmp.dir.readFileAlloc(
        testing.io,
        "config.gui",
        alloc,
        .limited(gui.max_file_size),
    );
    defer alloc.free(first);
    try testing.expect(std.mem.indexOf(u8, first, "font-size = 14") != null);

    try draft.set(.@"font-size", "font-size = 15\n");
    try draft.save(path);
    const backup = try tmp.dir.readFileAlloc(
        testing.io,
        "config.gui.bak",
        alloc,
        .limited(gui.max_file_size),
    );
    defer alloc.free(backup);
    try testing.expect(std.mem.indexOf(u8, backup, "font-size = 14") != null);
}

test "settings draft rejects external modifications" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{
        .sub_path = "config.gui",
        .data = "config-version = 1\nfont-size = 13\n",
    });
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", alloc);
    defer alloc.free(root);
    const path = try std.fs.path.join(alloc, &.{ root, "config.gui" });
    defer alloc.free(path);

    var draft = try Draft.load(alloc, path);
    defer draft.deinit();
    try draft.set(.@"font-size", "font-size = 14\n");
    try tmp.dir.writeFile(testing.io, .{
        .sub_path = "config.gui",
        .data = "config-version = 1\nfont-size = 99\n",
    });
    try tmp.dir.writeFile(testing.io, .{
        .sub_path = "config.gui.bak",
        .data = "existing backup\n",
    });

    try testing.expectError(error.ExternalModification, draft.save(path));
    const contents = try tmp.dir.readFileAlloc(
        testing.io,
        "config.gui",
        alloc,
        .limited(gui.max_file_size),
    );
    defer alloc.free(contents);
    try testing.expect(std.mem.indexOf(u8, contents, "font-size = 99") != null);
    const backup = try tmp.dir.readFileAlloc(
        testing.io,
        "config.gui.bak",
        alloc,
        .limited(gui.max_file_size),
    );
    defer alloc.free(backup);
    try testing.expectEqualStrings("existing backup\n", backup);
}

test "settings draft does not save invalid configuration" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{
        .sub_path = "config.gui",
        .data = "config-version = 1\nfont-size = 13\n",
    });
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", alloc);
    defer alloc.free(root);
    const path = try std.fs.path.join(alloc, &.{ root, "config.gui" });
    defer alloc.free(path);

    var draft = try Draft.load(alloc, path);
    defer draft.deinit();
    try draft.set(.@"font-size", "font-size = invalid\n");
    try testing.expectError(error.InvalidConfiguration, draft.save(path));
    const contents = try tmp.dir.readFileAlloc(
        testing.io,
        "config.gui",
        alloc,
        .limited(gui.max_file_size),
    );
    defer alloc.free(contents);
    try testing.expectEqualStrings(
        "config-version = 1\nfont-size = 13\n",
        contents,
    );
}
