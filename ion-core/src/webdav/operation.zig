//! Host-driven DAV protocol. No IO, credentials, threads, or automatic retries.
const std = @import("std");
const json = @import("json.zig");
const Target = @import("target.zig").Target;
const etag = @import("etag.zig");
const collection = @import("collection.zig");
const write_lock = @import("write_lock.zig");
const A = std.mem.Allocator;
pub const max_cipher = 32 * 1024 * 1024;
pub const Path = enum(u8) { base, container, folder, vault, probe, source, other, dest, upload };
const Body = enum { none, a, b, c, cipher };
const Cond = enum { create_only, missing, wrong, initial, updated, input };
const Code = enum { absent, missing, create, read, reject, put, move, reject_move, fetch, locked_write };
const Step = struct {
    code: Code,
    path: Path,
    body: Body = .none,
    cond: Cond = .create_only,
    dest: Path = .dest,
    expected: ?u1 = null,
    save: ?u1 = null,
    changed: bool = false,
    failure: []const u8 = "unsafe_conditions",
};
const Next = enum { finish, direct_write, move_probe, move_upload };
const Phase = enum { prepare, lock, check_lock, script, cleanup, unlock, terminal };
pub const Request = struct { method: u32, url: []const u8, headers: []const u8, body: []const u8, limit: u64, deadline: u64 };
pub const Response = struct { status: u32, transport: u32 = 0, headers: []const u8 = "[]", body: []const u8 = "" };
pub const Operation = struct {
    backing: A,
    arena: std.heap.ArenaAllocator,
    request_arena: std.heap.ArenaAllocator,
    target: Target,
    urls: [9][]const u8,
    data: []const u8,
    main_tag: ?[]const u8,
    probe_data: [3][]const u8,
    wrong: [2][]const u8,
    kind: u32,
    started: u64,
    last_time: u64,
    end: u64,
    request_id: u64 = 1,
    request: ?Request = null,
    issued: bool = false,
    phase: Phase = .prepare,
    prep: u8 = 0,
    creating_directory: bool = false,
    created_directory: [3]bool = @splat(false),
    plan: std.ArrayList(Step) = .empty,
    cursor: usize = 0,
    continuation: Next = .finish,
    tags: [9][2]?[]const u8 = @splat(.{ null, null }),
    reply_tag: [9]?[]const u8 = @splat(null),
    owned: [9]bool = @splat(false),
    clean_index: usize = 4,
    clean_delete: bool = false,
    clean_tag: ?[]const u8 = null,
    clean_end: u64 = 0,
    lock_token: ?[]const u8 = null,
    lock_unknown: bool = false,
    failure: ?[]const u8 = null,
    retry_after: u32 = 0,
    uncertain: bool = false,
    incomplete_cleanup: bool = false,
    present: bool = false,
    result_data: []const u8 = "",
    result_revision: []const u8 = "",

    pub fn create(backing: A, config: []const u8, kind: u32, data: []const u8, revision: []const u8, nonce: [32]u8, now: u64) !*Operation {
        if (kind < 1 or kind > 3 or now > std.math.maxInt(u64) - 300000 or (kind == 3 and (data.len == 0 or data.len > max_cipher)) or (kind != 3 and (data.len != 0 or revision.len != 0))) return error.invalid;
        var nonzero = false;
        for (nonce) |b| nonzero = nonzero or b != 0;
        if (!nonzero) return error.invalid;
        const self = try backing.create(Operation);
        self.* = .{ .backing = backing, .arena = std.heap.ArenaAllocator.init(backing), .request_arena = std.heap.ArenaAllocator.init(backing), .target = undefined, .urls = undefined, .data = "", .main_tag = null, .probe_data = undefined, .wrong = undefined, .kind = kind, .started = now, .last_time = now, .end = now + 300000 };
        errdefer self.destroy();
        const a = self.arena.allocator();
        self.target = try Target.init(a, config);
        self.data = try backing.dupe(u8, data);
        if (revision.len > 0) self.main_tag = try self.target.revisionTag(a, revision);
        self.urls[0] = self.target.base;
        self.urls[1] = try std.fmt.allocPrint(a, "{s}IonVault/", .{self.urls[0]});
        self.urls[2] = try std.fmt.allocPrint(a, "{s}{s}/", .{ self.urls[1], self.target.namespace });
        self.urls[3] = try std.fmt.allocPrint(a, "{s}personal-vault.enc", .{self.urls[2]});
        const hex = std.fmt.bytesToHex(nonce, .lower);
        for ([_][]const u8{ "probe", "move-source", "move-other", "move-target", "upload" }, 4..) |name, i| self.urls[i] = try std.fmt.allocPrint(a, "{s}.ion-{s}-{s}", .{ self.urls[2], name, hex });
        for (&self.probe_data, 0..) |*bytes, i| bytes.* = try std.fmt.allocPrint(a, "ion-probe-{s}-{d}", .{ hex, i });
        for (&self.wrong, 0..) |*tag, i| tag.* = try std.fmt.allocPrint(a, "\"ion-missing-{s}-{d}\"", .{ hex, i });
        return self;
    }
    pub fn destroy(self: *Operation) void {
        const backing = self.backing;
        backing.free(self.data);
        backing.free(self.result_data);
        self.plan.deinit(backing);
        self.request_arena.deinit();
        self.arena.deinit();
        backing.destroy(self);
    }
    fn allocator(self: *Operation) A {
        return self.arena.allocator();
    }
    fn body(self: *Operation, which: Body) []const u8 {
        return switch (which) {
            .none => "",
            .a => self.probe_data[0],
            .b => self.probe_data[1],
            .c => self.probe_data[2],
            .cipher => self.data,
        };
    }
    fn add(self: *Operation, s: Step) !void {
        if (self.plan.items.len >= 128) return error.invalid;
        try self.plan.append(self.backing, s);
    }
    fn read(self: *Operation, p: Path, b: Body, expected: ?u1, save: ?u1, changed: bool, failure: []const u8) !void {
        try self.add(.{ .code = .read, .path = p, .body = b, .expected = expected, .save = save, .changed = changed, .failure = failure });
    }
    fn replacement(self: *Operation, p: Path, first: Body, next_body: Body) !void {
        try self.add(.{ .code = .reject, .path = p, .body = next_body, .cond = .wrong });
        try self.read(p, first, 0, null, false, "unsafe_conditions");
        try self.add(.{ .code = .put, .path = p, .body = next_body, .cond = .initial });
        try self.read(p, next_body, null, 1, true, "unsafe_conditions");
        try self.add(.{ .code = .reject, .path = p, .body = first, .cond = .initial });
        try self.read(p, next_body, 1, null, false, "unsafe_conditions");
    }
    fn temporary(self: *Operation, p: Path, b: Body) !void {
        try self.add(.{ .code = .absent, .path = p, .failure = "remote_changed" });
        try self.add(.{ .code = .create, .path = p, .body = b, .failure = "remote_changed" });
        try self.read(p, b, null, 0, false, "remote_changed");
    }
    fn startPlan(self: *Operation, next_part: Next) !void {
        self.phase = .script;
        self.cursor = 0;
        self.plan.clearRetainingCapacity();
        switch (next_part) {
            .finish => {
                if (self.lock_token != null and !self.uncertain) {
                    self.phase = .unlock;
                    self.clean_end = self.last_time +| 5000;
                } else {
                    if (self.lock_token != null or self.lock_unknown) self.incomplete_cleanup = true;
                    self.phase = .terminal;
                }
            },
            .direct_write => {
                self.continuation = .finish;
                try self.add(.{ .code = .put, .path = .vault, .body = .cipher, .cond = if (self.main_tag != null) .input else .create_only, .failure = "remote_changed" });
                try self.read(.vault, .cipher, null, 0, false, "remote_changed");
            },
            .move_probe => {
                self.continuation = if (self.kind == 1) .finish else .move_upload;
                try self.temporary(.source, .a);
                try self.temporary(.other, .b);
                try self.add(.{ .code = .absent, .path = .dest, .failure = "unsafe_create" });
                try self.add(.{ .code = .move, .path = .source, .dest = .dest, .failure = "unsafe_create" });
                try self.read(.dest, .a, null, 0, false, "unsafe_create");
                try self.add(.{ .code = .reject_move, .path = .other, .dest = .dest });
                try self.read(.dest, .a, 0, null, false, "unsafe_create");
                try self.read(.other, .b, 0, null, false, "unsafe_create");
                try self.replacement(.dest, .a, .c);
            },
            .move_upload => {
                self.continuation = .finish;
                try self.temporary(.upload, .cipher);
                try self.add(.{ .code = .move, .path = .upload, .dest = .vault, .failure = "unsafe_create" });
                try self.read(.vault, .cipher, null, 0, false, "remote_changed");
            },
        }
    }
    fn startProtocol(self: *Operation) !void {
        self.phase = .script;
        self.cursor = 0;
        self.plan.clearRetainingCapacity();
        if (self.kind == 2) {
            self.continuation = .finish;
            try self.add(.{ .code = .fetch, .path = .vault });
            return;
        }
        self.continuation = if (self.kind == 1) .finish else .direct_write;
        try self.add(.{ .code = .absent, .path = .probe, .failure = "unsupported" });
        try self.add(.{ .code = .missing, .path = .probe, .body = .a, .cond = .missing });
        try self.add(.{ .code = .absent, .path = .probe, .failure = "unsafe_replace" });
        try self.add(.{ .code = .create, .path = .probe, .body = .a, .failure = "unsupported" });
        try self.read(.probe, .a, null, 0, false, "unsafe_conditions");
        try self.add(.{ .code = .locked_write, .path = .probe, .body = .b, .cond = .initial });
        try self.read(.probe, .a, 0, null, false, "unsafe_conditions");
        if (self.main_tag == null) {
            try self.add(.{ .code = .reject, .path = .probe, .body = .b });
            try self.read(.probe, .a, 0, null, false, "unsafe_conditions");
        }
        try self.replacement(.probe, .a, .b);
    }
    fn resetRequest(self: *Operation) void {
        self.request = null;
        self.issued = false;
        self.request_id += 1;
        _ = self.request_arena.reset(.free_all);
    }
    fn beginCleanup(self: *Operation, next_part: Next) void {
        self.phase = .cleanup;
        self.clean_index = 4;
        self.clean_delete = false;
        self.clean_tag = null;
        self.continuation = next_part;
        self.clean_end = @min(self.end, self.last_time +| 5000);
    }
    fn fail(self: *Operation, code: []const u8) void {
        self.failure = code;
        self.beginCleanup(.finish);
    }
    pub fn abort(self: *Operation, code: []const u8) void {
        if (self.phase == .terminal) return;
        for (self.owned) |owned| self.incomplete_cleanup = self.incomplete_cleanup or owned;
        self.incomplete_cleanup = self.incomplete_cleanup or self.lock_token != null or self.lock_unknown;
        self.failure = code;
        self.phase = .terminal;
        self.resetRequest();
    }
    pub fn cancel(self: *Operation) void {
        self.abort("cancelled");
    }
    pub fn tick(self: *Operation, now: u64) !void {
        if (now < self.last_time) return error.sequence;
        self.last_time = now;
        if (self.phase == .terminal) return;
        if (self.phase == .cleanup and now >= self.clean_end) {
            for (self.owned) |owned| self.incomplete_cleanup = self.incomplete_cleanup or owned;
            self.owned = @splat(false);
            self.resetRequest();
            if (self.continuation != .finish and now >= self.end) {
                self.failure = "timeout";
                try self.startPlan(.finish);
            } else try self.startPlan(self.continuation);
            return;
        }
        if (self.phase == .unlock) {
            if (now >= self.clean_end) self.abort(self.failure orelse "timeout");
            return;
        }
        if (now >= self.end) {
            self.abort("timeout");
            return;
        }
        if (self.request) |r| if (now >= r.deadline) {
            self.resetRequest();
            if (self.phase == .cleanup) {
                self.incomplete_cleanup = true;
                self.owned[self.clean_index] = false;
                self.clean_index += 1;
                self.clean_delete = false;
            } else self.fail("timeout");
        };
    }
    fn condition(self: *Operation, s: Step) !?[]const u8 {
        return switch (s.cond) {
            .create_only => null,
            .missing => self.wrong[0],
            .wrong => if (self.tags[@backingInt(s.path)][0]) |tag| (if (std.mem.eql(u8, tag, self.wrong[0])) self.wrong[1] else self.wrong[0]) else self.wrong[0],
            .initial => self.tags[@backingInt(s.path)][0] orelse return error.invalid,
            .updated => self.tags[@backingInt(s.path)][1] orelse return error.invalid,
            .input => self.main_tag orelse return error.invalid,
        };
    }
    fn headers(self: *Operation, method: u32, condition_tag: ?[]const u8, destination: ?[]const u8, omit_lock: bool) ![]const u8 {
        const alloc = self.request_arena.allocator();
        const base = "[[\"Accept-Encoding\",\"identity\"],[\"Cache-Control\",\"no-store\"]";
        if (method == 1) return base ++ ",[\"Depth\",\"0\"],[\"Content-Type\",\"application/xml; charset=utf-8\"]]";
        if (method == 7) return base ++ ",[\"Depth\",\"infinity\"],[\"Timeout\",\"Infinite\"],[\"Content-Type\",\"application/xml; charset=utf-8\"]]";
        if (method == 8) return std.fmt.allocPrint(alloc, "{s},[\"Lock-Token\",{s}]]", .{ base, try json.quote(alloc, self.lock_token.?) });
        var fields: []const u8 = base;
        if (method == 4 or method == 6) {
            const field = if (condition_tag != null) "If-Match" else "If-None-Match";
            fields = try std.fmt.allocPrint(alloc, "{s},[\"{s}\",{s}],[\"Content-Type\",\"application/octet-stream\"]", .{ base, field, try json.quote(alloc, condition_tag orelse "*") });
        } else if (method == 5) {
            fields = try std.fmt.allocPrint(alloc, "{s},[\"Destination\",{s}],[\"Overwrite\",\"F\"]", .{ base, try json.quote(alloc, destination.?) });
        }
        if (!omit_lock and (method == 4 or method == 5 or method == 6)) {
            const token = self.lock_token orelse return error.invalid;
            const tagged = try std.fmt.allocPrint(alloc, "<{s}> ({s})", .{ self.urls[2], token });
            fields = try std.fmt.allocPrint(alloc, "{s},[\"If\",{s}]", .{ fields, try json.quote(alloc, tagged) });
        }
        return std.fmt.allocPrint(alloc, "{s}]", .{fields});
    }
    pub fn next(self: *Operation, now: u64) !?Request {
        try self.tick(now);
        if (self.phase == .terminal) return null;
        if (self.request) |r| return r;
        var method: u32 = 3;
        var p: usize = 0;
        var payload: []const u8 = "";
        var condition_tag: ?[]const u8 = null;
        var destination: ?[]const u8 = null;
        var limit: u64 = 65536;
        var omit_lock = false;
        if (self.phase == .prepare) {
            p = self.prep;
            method = if (self.creating_directory) 2 else 1;
        }
        if (self.phase == .lock or self.phase == .check_lock or self.phase == .unlock) {
            p = 2;
            method = if (self.phase == .unlock) 8 else 7;
            if (method == 7) payload = write_lock.request_body;
        }
        if (self.phase == .script) {
            if (self.cursor == self.plan.items.len) {
                self.beginCleanup(self.continuation);
                return self.next(now);
            }
            const s = self.plan.items[self.cursor];
            p = @backingInt(s.path);
            payload = self.body(s.body);
            switch (s.code) {
                .absent, .read, .fetch => {
                    method = 3;
                    limit = max_cipher;
                    payload = "";
                },
                .missing, .create, .reject, .put, .locked_write => {
                    method = 4;
                    condition_tag = try self.condition(s);
                    omit_lock = s.code == .locked_write;
                },
                .move, .reject_move => {
                    method = 5;
                    destination = self.urls[@backingInt(s.dest)];
                },
            }
        }
        if (self.phase == .cleanup) {
            while (self.clean_index < 9 and !self.owned[self.clean_index]) self.clean_index += 1;
            if (self.clean_index == 9) {
                try self.startPlan(self.continuation);
                return self.next(now);
            }
            p = self.clean_index;
            method = if (self.clean_delete) 6 else 3;
            limit = if (self.clean_delete) 65536 else max_cipher;
            condition_tag = self.clean_tag;
        }
        if (method == 1) payload = "<?xml version=\"1.0\"?><d:propfind xmlns:d=\"DAV:\"><d:prop><d:resourcetype/></d:prop></d:propfind>";
        self.request = .{ .method = method, .url = self.urls[p], .headers = try self.headers(method, condition_tag, destination, omit_lock), .body = payload, .limit = limit, .deadline = @min(if (self.phase == .cleanup or self.phase == .unlock) self.clean_end else self.end, now +| 30000) };
        return self.request;
    }
    pub fn emit(self: *Operation) void {
        self.issued = true;
        if (self.request) |r| {
            if (r.method == 7) self.lock_unknown = true;
            if (r.method == 4 and std.mem.eql(u8, r.url, self.urls[3])) self.uncertain = true;
            if (r.method == 5 and self.phase == .script and self.plan.items[self.cursor].dest == .vault) self.uncertain = true;
        }
    }
    fn snapshot(self: *Operation, alloc: A, r: Response, h: Headers) ![]const u8 {
        _ = self;
        if (r.status != 200 or r.body.len == 0) return error.invalid;
        if (h.encoding) |encoding| if (!std.ascii.eqlIgnoreCase(encoding, "identity")) return error.invalid;
        return alloc.dupe(u8, etag.validate(h.etag) catch return error.unsupported);
    }
    fn reply(self: *Operation, p: usize, h: Headers) !void {
        self.reply_tag[p] = if (h.etag) |tag| try self.allocator().dupe(u8, etag.validate(tag) catch return error.unsupported) else null;
    }
    pub fn supply(self: *Operation, now: u64, r: Response) !void {
        if (!self.issued or self.request == null or self.phase == .terminal or now < self.last_time) return error.sequence;
        const req = self.request.?;
        try self.tick(now);
        if (self.request == null or self.phase == .terminal) return error.sequence;
        var arena = std.heap.ArenaAllocator.init(self.backing);
        defer arena.deinit();
        const alloc = arena.allocator();
        if (r.transport > 6 or (r.transport == 0 and (r.status < 100 or r.status > 599)) or (r.transport != 0 and r.status != 0)) return error.invalid;
        defer self.resetRequest();
        if (self.phase == .unlock) {
            if (r.transport != 0 or r.status != 204 or self.lock_unknown) {
                self.incomplete_cleanup = true;
                if (self.failure == null) self.failure = "unsafe_conditions";
            } else {
                self.lock_token = null;
            }
            self.phase = .terminal;
            return;
        }
        if (r.transport == 4) {
            self.cancel();
            return;
        }
        if (r.body.len > req.limit) {
            if (self.phase == .cleanup) {
                self.cleanupFailed();
            } else self.fail("invalid");
            return;
        }
        const h = Headers.parse(alloc, r.headers) catch |err| {
            if (err == error.OutOfMemory) return err;
            if (self.phase == .cleanup) self.cleanupFailed() else self.fail("invalid");
            return;
        };
        if (self.phase == .cleanup) {
            try self.cleanupResponse(r, h);
            return;
        }
        if (r.transport != 0) {
            self.fail(switch (r.transport) {
                1 => "offline",
                2 => "timeout",
                3 => "tls",
                5 => "invalid",
                else => "service_unavailable",
            });
            return;
        }
        if (req.method == 7 and r.status >= 400 and r.status < 500) self.lock_unknown = false;
        if (common(r.status)) |failure| {
            self.retry_after = h.retry;
            self.fail(failure);
            return;
        }
        if (self.phase == .prepare) {
            if (self.creating_directory) {
                if (r.status != 201 and r.status != 405) {
                    self.fail("invalid");
                    return;
                }
                self.creating_directory = false;
                return;
            }
            if (r.status == 404) {
                if (self.prep == 0) {
                    self.fail("invalid");
                } else if (self.kind == 2) {
                    self.phase = .terminal;
                } else {
                    if (self.created_directory[self.prep]) {
                        self.fail("invalid");
                        return;
                    }
                    self.created_directory[self.prep] = true;
                    self.creating_directory = true;
                }
                return;
            }
            if (r.status != 207 or !(try collection.valid(alloc, r.body, req.url))) {
                self.fail("unsupported");
                return;
            }
            self.prep += 1;
            if (self.prep == 3) {
                if (self.kind == 2) try self.startProtocol() else self.phase = .lock;
            }
            return;
        }
        if (self.phase == .lock) {
            if (r.status == 423) {
                self.fail("write_locked");
                return;
            }
            const token = h.lock_token orelse {
                self.fail("unsafe_conditions");
                return;
            };
            if (r.status != 200 or !write_lock.validToken(token)) {
                self.fail("unsafe_conditions");
                return;
            }
            self.lock_token = try self.allocator().dupe(u8, token);
            self.lock_unknown = false;
            if ((h.encoding != null and !std.ascii.eqlIgnoreCase(h.encoding.?, "identity")) or !write_lock.valid(r.body, token)) {
                self.fail("unsafe_conditions");
                return;
            }
            self.phase = .check_lock;
            return;
        }
        if (self.phase == .check_lock) {
            if (r.status != 423) {
                self.fail("unsafe_conditions");
                return;
            }
            try self.startProtocol();
            return;
        }
        const s = self.plan.items[self.cursor];
        const p = @backingInt(s.path);
        switch (s.code) {
            .absent => if (r.status != 404) {
                if (std.mem.eql(u8, s.failure, "unsafe_replace")) self.owned[p] = true;
                self.fail(s.failure);
                return;
            },
            .missing => if (r.status != 409 and r.status != 412) {
                if (success(r.status)) self.owned[p] = true;
                self.fail(if (success(r.status)) "unsafe_replace" else "unsupported");
                return;
            },
            .create => {
                if (r.status != 201) {
                    self.fail(s.failure);
                    return;
                }
                self.owned[p] = true;
                self.reply(p, h) catch |err| {
                    if (err == error.OutOfMemory) return err;
                    self.fail(s.failure);
                    return;
                };
            },
            .reject => if (r.status != 409 and r.status != 412) {
                if (success(r.status) and s.cond == .create_only) {
                    self.beginCleanup(.move_probe);
                } else self.fail(if (success(r.status)) "unsafe_replace" else "unsupported");
                return;
            },
            .locked_write => if (r.status != 423 and r.status != 207) {
                self.fail("unsafe_conditions");
                return;
            },
            .put => {
                if (r.status == 409 or r.status == 412) {
                    if (s.path == .vault) self.uncertain = false;
                    self.fail("remote_changed");
                    return;
                }
                if (!success(r.status)) {
                    self.fail("unsupported");
                    return;
                }
                self.reply(p, h) catch |err| {
                    if (err == error.OutOfMemory) return err;
                    self.fail("unsupported");
                    return;
                };
            },
            .read => {
                const tag = self.snapshot(alloc, r, h) catch |err| {
                    if (err == error.OutOfMemory) return err;
                    self.fail(s.failure);
                    return;
                };
                if (!std.mem.eql(u8, r.body, self.body(s.body))) {
                    self.fail(s.failure);
                    return;
                }
                if (self.reply_tag[p]) |prior| if (!std.mem.eql(u8, prior, tag)) {
                    self.fail(s.failure);
                    return;
                };
                if (s.expected) |slot| if (self.tags[p][slot] == null or !std.mem.eql(u8, self.tags[p][slot].?, tag)) {
                    self.fail(s.failure);
                    return;
                };
                if (s.changed and (self.tags[p][0] == null or std.mem.eql(u8, self.tags[p][0].?, tag))) {
                    self.fail("unsafe_conditions");
                    return;
                }
                if (s.save) |slot| self.tags[p][slot] = try self.allocator().dupe(u8, tag);
                self.reply_tag[p] = null;
                if (s.path == .vault) {
                    self.result_revision = try self.target.revision(self.allocator(), tag);
                    self.present = true;
                    self.uncertain = false;
                }
            },
            .move => {
                if ((r.status == 409 or r.status == 412) and s.dest == .vault) {
                    self.uncertain = false;
                    self.fail("remote_changed");
                    return;
                }
                if (r.status != 201) {
                    self.fail(s.failure);
                    return;
                }
                self.owned[p] = false;
                const dest = @backingInt(s.dest);
                if (s.dest != .vault) self.owned[dest] = true;
                self.reply(dest, h) catch |err| {
                    if (err == error.OutOfMemory) return err;
                    self.fail(s.failure);
                    return;
                };
            },
            .reject_move => if (r.status != 409 and r.status != 412) {
                self.fail("unsafe_create");
                return;
            },
            .fetch => {
                if (r.status == 404) {
                    self.phase = .terminal;
                    return;
                }
                const tag = self.snapshot(alloc, r, h) catch |err| {
                    if (err == error.OutOfMemory) return err;
                    self.fail(@errorName(err));
                    return;
                };
                self.result_data = try self.backing.dupe(u8, r.body);
                self.result_revision = try self.target.revision(self.allocator(), tag);
                self.present = true;
            },
        }
        self.cursor += 1;
    }
    fn cleanupFailed(self: *Operation) void {
        self.incomplete_cleanup = true;
        self.owned[self.clean_index] = false;
        self.clean_index += 1;
        self.clean_delete = false;
        self.clean_tag = null;
    }
    fn cleanupResponse(self: *Operation, r: Response, h: Headers) !void {
        if (r.transport != 0) {
            self.cleanupFailed();
            return;
        }
        if (self.clean_delete) {
            if (r.status != 200 and r.status != 204 and r.status != 404) self.incomplete_cleanup = true;
            self.owned[self.clean_index] = false;
            self.clean_index += 1;
            self.clean_delete = false;
            self.clean_tag = null;
            return;
        }
        if (r.status == 404) {
            self.owned[self.clean_index] = false;
            self.clean_index += 1;
            return;
        }
        if (r.status != 200) {
            self.cleanupFailed();
            return;
        }
        const tag = etag.validate(h.etag) catch {
            self.cleanupFailed();
            return;
        };
        self.clean_tag = try self.allocator().dupe(u8, tag);
        self.clean_delete = true;
    }
};
fn success(status: u32) bool {
    return status == 200 or status == 201 or status == 204;
}
fn common(status: u32) ?[]const u8 {
    return switch (status) {
        401 => "authentication",
        403 => "permission",
        507 => "quota",
        429 => "rate_limited",
        503, 500...502, 504...506, 508...599 => "service_unavailable",
        300...399 => "unsupported",
        else => null,
    };
}
const Headers = struct {
    etag: ?[]const u8 = null,
    encoding: ?[]const u8 = null,
    lock_token: ?[]const u8 = null,
    retry: u32 = 0,
    fn parse(a: A, bytes: []const u8) !Headers {
        const parsed = try json.parse(a, bytes, 65536); // result borrowed from caller's response arena
        const v = parsed.value;
        if (v != .array) return error.invalid;
        var result: Headers = .{};
        var retry_seen = false;
        for (v.array.items) |pair| {
            if (pair != .array or pair.array.items.len != 2 or pair.array.items[0] != .string or pair.array.items[1] != .string) return error.invalid;
            const name = pair.array.items[0].string;
            const value = pair.array.items[1].string;
            if (name.len == 0) return error.invalid;
            for (name) |b| if (!std.ascii.isAlphanumeric(b) and std.mem.indexOfScalar(u8, "!#$%&'*+-.^_`|~", b) == null) return error.invalid;
            for (value) |b| if (b == 0 or b == 10 or b == 13) return error.invalid;
            if (std.ascii.eqlIgnoreCase(name, "etag")) {
                if (result.etag != null) return error.invalid;
                result.etag = value;
            }
            if (std.ascii.eqlIgnoreCase(name, "content-encoding")) {
                if (result.encoding != null) return error.invalid;
                result.encoding = value;
            }
            if (std.ascii.eqlIgnoreCase(name, "lock-token")) {
                if (result.lock_token != null) return error.invalid;
                result.lock_token = value;
            }
            if (std.ascii.eqlIgnoreCase(name, "retry-after")) {
                if (retry_seen) return error.invalid;
                retry_seen = true;
                var digits = value.len > 0;
                for (value) |b| digits = digits and std.ascii.isDigit(b);
                if (digits) {
                    const n = std.fmt.parseInt(u32, value, 10) catch 0;
                    if (n >= 1 and n <= 86400) result.retry = n;
                }
            }
        }
        return result;
    }
};
