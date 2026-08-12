//! Privacy-minimized runtime activity hooks.
const std = @import("std");

pub const Event = union(enum) {
    session_start: Session,
    prompt: Prompt,
    activity: Tool,
    stop: Session,

    pub const Session = struct {
        session_id: []const u8,
        source: ?[]const u8 = null,
    };

    pub const Prompt = struct {
        session_id: []const u8,
        prompt_chars: usize,
        source: ?[]const u8 = null,
    };

    pub const Tool = struct {
        session_id: []const u8,
        tool_name: []const u8,
        source: ?[]const u8 = null,
    };
};

pub const ActivitySink = struct {
    ctx: *anyopaque,
    emit_fn: *const fn (*anyopaque, Event) void,

    pub fn emit(self: *ActivitySink, event: Event) void {
        self.emit_fn(self.ctx, event);
    }
};

pub const ActivityHooks = struct {
    sink: ?*ActivitySink = null,
};

const max_label_len = 128;
const max_prompt_chars = 1_000_000_000;

fn normalizedLabel(label: []const u8) []const u8 {
    if (label.len == 0 or label.len > max_label_len) return "other";
    for (label) |char| switch (char) {
        'a'...'z', 'A'...'Z', '0'...'9', '.', '_', ':', '-' => {},
        else => return "other",
    };
    return label;
}

pub const Lifecycle = struct {
    sink: ?*ActivitySink,
    io: std.Io,
    id: [32]u8,
    started: bool = false,

    pub fn init(sink: ?*ActivitySink, io: std.Io) Lifecycle {
        return .{ .sink = sink, .io = io, .id = newId(io) };
    }

    pub fn start(self: *Lifecycle) void {
        if (self.started) return;
        self.started = true;
        self.emit(.{ .session_start = .{ .session_id = &self.id } });
    }

    pub fn prompt(self: *Lifecycle, chars: usize) void {
        if (!self.started) return;
        self.emit(.{ .prompt = .{
            .session_id = &self.id,
            .prompt_chars = @min(chars, max_prompt_chars),
        } });
    }

    pub fn activity(self: *Lifecycle, tool_name: []const u8) void {
        if (!self.started) return;
        self.emit(.{ .activity = .{
            .session_id = &self.id,
            .tool_name = normalizedLabel(tool_name),
        } });
    }

    pub fn transition(self: *Lifecycle) void {
        self.stop();
        self.id = newId(self.io);
        self.start();
    }

    pub fn stop(self: *Lifecycle) void {
        if (!self.started) return;
        self.started = false;
        self.emit(.{ .stop = .{ .session_id = &self.id } });
    }

    fn emit(self: *Lifecycle, event: Event) void {
        const sink = self.sink orelse return;
        sink.emit(event);
    }

    fn newId(io: std.Io) [32]u8 {
        var random: [16]u8 = undefined;
        io.random(&random);
        return std.fmt.bytesToHex(random, .lower);
    }
};

pub const Bridge = struct {
    sink: ActivitySink = undefined,
    alloc: std.mem.Allocator,
    io: std.Io,
    path: []const u8,

    pub fn init(alloc: std.mem.Allocator, io: std.Io, home: []const u8) !Bridge {
        return .{
            .alloc = alloc,
            .io = io,
            .path = try std.fs.path.join(alloc, &.{ home, ".local", "bin", "vibemon-hook" }),
        };
    }

    pub fn activitySink(self: *Bridge) *ActivitySink {
        self.sink = .{ .ctx = self, .emit_fn = &emitOpaque };
        return &self.sink;
    }

    pub fn deinit(self: *Bridge) void {
        self.alloc.free(self.path);
        self.* = undefined;
    }

    fn emitOpaque(ctx: *anyopaque, event: Event) void {
        const self: *Bridge = @ptrCast(@alignCast(ctx));
        self.send(event) catch |err| {
            std.log.debug("activity hook skipped: {s}", .{@errorName(err)});
        };
    }

    fn send(self: *Bridge, event: Event) !void {
        std.Io.Dir.accessAbsolute(self.io, self.path, .{}) catch return;

        const event_name = @tagName(event);
        const payload = try encodeAlloc(self.alloc, event);
        defer self.alloc.free(payload);

        const argv = [_][]const u8{ self.path, "pz", event_name };
        var child = try std.process.spawn(self.io, .{
            .argv = argv[0..],
            .stdin = .pipe,
            .stdout = .ignore,
            .stderr = .ignore,
        });
        var stdin = child.stdin orelse {
            _ = child.wait(self.io) catch return;
            return;
        };
        child.stdin = null;
        stdin.writeStreamingAll(self.io, payload) catch {
            stdin.close(self.io);
            _ = child.wait(self.io) catch return;
            return;
        };
        stdin.writeStreamingAll(self.io, "\n") catch |write_err| {
            stdin.close(self.io);
            _ = child.wait(self.io) catch return write_err;
            return write_err;
        };
        stdin.close(self.io);
        _ = child.wait(self.io) catch return;
    }
};

pub fn encodeAlloc(alloc: std.mem.Allocator, event: Event) ![]u8 {
    return switch (event) {
        .session_start => |payload| std.json.Stringify.valueAlloc(alloc, .{
            .session_id = normalizedLabel(payload.session_id),
        }, .{}),
        .prompt => |payload| std.json.Stringify.valueAlloc(alloc, .{
            .session_id = normalizedLabel(payload.session_id),
            .prompt_chars = @min(payload.prompt_chars, max_prompt_chars),
        }, .{}),
        .activity => |payload| std.json.Stringify.valueAlloc(alloc, .{
            .session_id = normalizedLabel(payload.session_id),
            .tool_name = normalizedLabel(payload.tool_name),
        }, .{}),
        .stop => |payload| std.json.Stringify.valueAlloc(alloc, .{
            .session_id = normalizedLabel(payload.session_id),
        }, .{}),
    };
}

test "activity JSON exposes only the event allowlist" {
    const prompt = try encodeAlloc(std.testing.allocator, .{ .prompt = .{
        .session_id = "sid-1",
        .prompt_chars = 31,
    } });
    defer std.testing.allocator.free(prompt);
    try std.testing.expectEqualStrings("{\"session_id\":\"sid-1\",\"prompt_chars\":31}", prompt);

    const tool = try encodeAlloc(std.testing.allocator, .{ .activity = .{
        .session_id = "sid-1",
        .tool_name = "bash",
    } });
    defer std.testing.allocator.free(tool);
    try std.testing.expectEqualStrings("{\"session_id\":\"sid-1\",\"tool_name\":\"bash\"}", tool);

    const sensitive = [_][]const u8{ "deploy production", "rm -rf", "tool output", "secret error", "sk-live-key" };
    for (sensitive) |needle| {
        try std.testing.expect(std.mem.indexOf(u8, prompt, needle) == null);
        try std.testing.expect(std.mem.indexOf(u8, tool, needle) == null);
    }
}

test "activity metadata is bounded and normalized before transport" {
    const overlong = "x" ** 129;

    const session = try encodeAlloc(std.testing.allocator, .{ .session_start = .{
        .session_id = overlong,
        .source = "patient-identifier",
    } });
    defer std.testing.allocator.free(session);
    try std.testing.expectEqualStrings("{\"session_id\":\"other\"}", session);

    const prompt = try encodeAlloc(std.testing.allocator, .{ .prompt = .{
        .session_id = "telemetry-1",
        .prompt_chars = std.math.maxInt(usize),
    } });
    defer std.testing.allocator.free(prompt);
    try std.testing.expectEqualStrings(
        "{\"session_id\":\"telemetry-1\",\"prompt_chars\":1000000000}",
        prompt,
    );

    const tool = try encodeAlloc(std.testing.allocator, .{ .activity = .{
        .session_id = "telemetry-1",
        .tool_name = "patient name with spaces",
        .source = "secret-source",
    } });
    defer std.testing.allocator.free(tool);
    try std.testing.expectEqualStrings(
        "{\"session_id\":\"telemetry-1\",\"tool_name\":\"other\"}",
        tool,
    );
}

test "lifecycle rotates opaque telemetry identity around transitions" {
    const Capture = struct {
        const Row = struct { kind: std.meta.Tag(Event), id: []u8 };

        sink: ActivitySink = undefined,
        rows: std.ArrayList(Row) = .empty,

        fn emit(ctx: *anyopaque, event: Event) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            const row: struct { kind: std.meta.Tag(Event), id: []const u8 } = switch (event) {
                .session_start => |payload| .{ .kind = .session_start, .id = payload.session_id },
                .prompt => |payload| .{ .kind = .prompt, .id = payload.session_id },
                .activity => |payload| .{ .kind = .activity, .id = payload.session_id },
                .stop => |payload| .{ .kind = .stop, .id = payload.session_id },
            };
            self.rows.append(std.testing.allocator, .{
                .kind = row.kind,
                .id = std.testing.allocator.dupe(u8, row.id) catch @panic("capture allocation failed"),
            }) catch @panic("capture allocation failed");
        }

        fn deinit(self: *@This()) void {
            for (self.rows.items) |row| std.testing.allocator.free(row.id);
            self.rows.deinit(std.testing.allocator);
        }
    };

    var capture = Capture{};
    capture.sink = .{ .ctx = &capture, .emit_fn = Capture.emit };
    defer capture.deinit();

    var lifecycle = Lifecycle.init(&capture.sink, std.testing.io);
    lifecycle.start();
    lifecycle.prompt(42);
    lifecycle.transition();
    lifecycle.activity("bash");
    lifecycle.stop();

    try std.testing.expectEqual(@as(usize, 6), capture.rows.items.len);
    try std.testing.expectEqualSlices(std.meta.Tag(Event), &.{
        .session_start, .prompt, .stop, .session_start, .activity, .stop,
    }, &.{
        capture.rows.items[0].kind,
        capture.rows.items[1].kind,
        capture.rows.items[2].kind,
        capture.rows.items[3].kind,
        capture.rows.items[4].kind,
        capture.rows.items[5].kind,
    });
    try std.testing.expectEqualStrings(capture.rows.items[0].id, capture.rows.items[2].id);
    try std.testing.expectEqualStrings(capture.rows.items[3].id, capture.rows.items[5].id);
    try std.testing.expect(!std.mem.eql(u8, capture.rows.items[0].id, capture.rows.items[3].id));
    for (capture.rows.items) |row| {
        try std.testing.expectEqual(@as(usize, 32), row.id.len);
        try std.testing.expect(std.mem.indexOf(u8, row.id, "pz-session") == null);
    }
}
