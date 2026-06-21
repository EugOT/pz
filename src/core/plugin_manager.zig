//! Plugin lifecycle manager — the EXT-WIRE orchestration layer.
//!
//! The four extension registries (EXT1 prompts/context, EXT2 plugin tools,
//! EXT3 custom commands, EXT4 panels/rpc) are individually inert until wired.
//! This module owns the lifecycle that plugs the *tool* registry (EXT2) and the
//! *panel* registry (EXT4) into the live runtime behind a single gate:
//!
//!   discover → validate → order (topo) → load → init → deinit
//!
//! Responsibilities:
//!   * Discover `<home>/.pz/tools/*/PLUGIN.md` via `tools/plugin.zig` (which
//!     parses name/handler/requires_tools and runs the policy gate, surfacing
//!     blocked plugins instead of dropping them).
//!   * Parse the dependency frontmatter this manager owns — `requires_pz_version`
//!     and `requires_plugins` — and VALIDATE it: an unsatisfiable version bound,
//!     a missing dependency, or a dependency cycle is a surfaced, named error,
//!     never a silent skip.
//!   * Topologically order plugins so a plugin's deps init before it does.
//!   * Build the EXT2 tool `Runtime` (dispatch + audit) and EXT4 `PanelRegistry`
//!     so the runtime just calls `Manager.init`/`Manager.deinit`.
//!   * Record the loaded plugins (name + dir) so they can be written into the
//!     session metadata.
//!
//! Config gate: `plugins_allowed=false` disables discovery entirely — no
//! filesystem scan, no tools registered, no panels rendered. The posture is the
//! point of a security-sensitive surface, so it is checked first.
const std = @import("std");
const build_options = @import("build_options");
const audit = @import("audit.zig");
const policy = @import("policy.zig");
const plugin = @import("tools/plugin.zig");
const panels = @import("../modes/tui/panels.zig");

fn defaultIo() std.Io {
    return @import("rt_io.zig").default();
}

/// Errors this manager surfaces. Discovery/IO errors propagate from the
/// underlying modules; these are the lifecycle-specific faults.
pub const Error = error{
    /// A plugin's `requires_plugins` names a plugin that is not installed (or
    /// was blocked by policy and therefore not loaded).
    MissingDependency,
    /// The `requires_plugins` graph contains a cycle. Surfaced, not skipped.
    DependencyCycle,
    /// A plugin's `requires_pz_version` is not satisfied by the running build.
    VersionMismatch,
    /// Allocation failure while parsing deps / building the dependency order.
    OutOfMemory,
};

/// The metadata this manager parses on top of EXT2's `PluginMeta`. EXT2 owns
/// name/handler/requires_tools + the policy gate; the *dependency* contract
/// (version bound + plugin deps) is this manager's responsibility.
pub const Deps = struct {
    /// Minimum pz version required, e.g. "0.1.0". Empty = no bound.
    requires_pz_version: []const u8 = "",
    /// Other plugin names (their `name:` frontmatter) that must load first.
    requires_plugins: []const []const u8 = &.{},
};

/// A plugin that successfully discovered, validated, and ordered. Recorded in
/// session metadata. Slices are borrowed from the EXT2 `Loaded` set this
/// manager owns, so a `LoadedPlugin` is valid only while the `Manager` lives.
pub const LoadedPlugin = struct {
    name: []const u8,
    dir_name: []const u8,
};

/// Serializable reference to a loaded plugin, written into the session's
/// metadata so a resumed session knows which plugins were active. This is the
/// session-metadata record type EXT-WIRE owns; the session store persists it
/// alongside the model/provider header. Slices borrow from the `Manager`.
pub const PluginRef = struct {
    name: []const u8,
    dir_name: []const u8,
};

/// Context handed to a plugin at init. Mirrors the PLUGIN.md contract: a plugin
/// gets the process allocator, the resolved home, and a borrowed pointer to the
/// session store so it can read/append session state. `store` is `*anyopaque`
/// to avoid a hard dependency cycle on `core.session`; callers cast it back.
pub const PluginCtx = struct {
    allocator: std.mem.Allocator,
    home: ?[]const u8,
    store: ?*anyopaque = null,
};

/// Build a `policy.Policy` view for the plugin gate from runtime policy state.
/// Mirrors `RuntimePolicy.allows`: when no policy files are loaded
/// (`has_files == false`) the gate is permissive (allow every requirement);
/// otherwise the resolved rule set drives the gate (default-deny).
pub const GateInput = struct {
    rules: []const policy.Rule,
    enforced: bool,
};

/// Parse the dependency frontmatter (`requires_pz_version`, `requires_plugins`)
/// from a PLUGIN.md document. Returns `Deps` with allocated slices; free with
/// `freeDeps`. A document with neither key yields empty defaults (a plugin with
/// no declared deps is valid). Unlike the tool-name parse in `tools/plugin.zig`,
/// this never rejects — the EXT2 parse already validated name/handler.
pub fn parseDeps(alloc: std.mem.Allocator, raw: []const u8) !Deps {
    var content = raw;
    if (content.len >= 3 and content[0] == 0xEF and content[1] == 0xBB and content[2] == 0xBF) {
        content = content[3..];
    }
    const open_end = if (std.mem.startsWith(u8, content, "---\r\n"))
        @as(usize, 5)
    else if (std.mem.startsWith(u8, content, "---\n"))
        @as(usize, 4)
    else
        return .{};

    const after_open = content[open_end..];
    const close_idx = findClosingFence(after_open) orelse return .{};
    const fm_block = after_open[0..close_idx];

    var version_d: ?[]const u8 = null;
    errdefer if (version_d) |v| alloc.free(v);
    var reqs: ?[]const []const u8 = null;
    errdefer if (reqs) |rs| {
        for (rs) |r| alloc.free(r);
        alloc.free(rs);
    };

    var it = LineIter{ .buf = fm_block };
    while (it.next()) |line| {
        const kv = parseKV(line) orelse continue;
        if (std.mem.eql(u8, kv[0], "requires_pz_version")) {
            if (version_d) |old| alloc.free(old);
            version_d = try alloc.dupe(u8, stripQuotes(kv[1]));
        } else if (std.mem.eql(u8, kv[0], "requires_plugins")) {
            if (reqs) |old| {
                for (old) |r| alloc.free(r);
                alloc.free(old);
            }
            reqs = try parseList(alloc, kv[1]);
        }
    }

    return .{
        .requires_pz_version = version_d orelse try alloc.dupe(u8, ""),
        .requires_plugins = reqs orelse try alloc.alloc([]const u8, 0),
    };
}

pub fn freeDeps(alloc: std.mem.Allocator, deps: Deps) void {
    alloc.free(deps.requires_pz_version);
    for (deps.requires_plugins) |r| alloc.free(r);
    alloc.free(deps.requires_plugins);
}

/// Compare two dotted version strings ("a.b.c"). Returns true when `have` is
/// >= `want`. Numeric, component-wise; missing components count as 0. A
/// malformed component is treated as 0 (the version bound is advisory, the hard
/// security boundary is the policy gate, not the version string).
pub fn versionSatisfies(have: []const u8, want: []const u8) bool {
    if (want.len == 0) return true;
    var hi = std.mem.splitScalar(u8, have, '.');
    var wi = std.mem.splitScalar(u8, want, '.');
    while (true) {
        const hs = hi.next();
        const ws = wi.next();
        if (ws == null) return true; // want exhausted, have satisfied all bounds
        const wv = parseComponent(ws.?);
        const hv = if (hs) |s| parseComponent(s) else 0;
        if (hv > wv) return true;
        if (hv < wv) return false;
        // equal so far: keep comparing
    }
}

fn parseComponent(s: []const u8) u64 {
    // Strip a leading non-digit prerelease/build noise lazily: parse the leading
    // digit run only.
    var end: usize = 0;
    while (end < s.len and s[end] >= '0' and s[end] <= '9') : (end += 1) {}
    if (end == 0) return 0;
    return std.fmt.parseInt(u64, s[0..end], 10) catch 0;
}

/// The fully-initialized plugin layer. Owns the EXT2 tool runtime, the EXT4
/// panel registry, the parsed dependency set, and the topologically ordered
/// list of loaded plugins recorded for session metadata.
pub const Manager = struct {
    alloc: std.mem.Allocator,
    enabled: bool,
    /// EXT2 tool runtime (null when plugins are disabled or none loaded). Owns
    /// the `Loaded` set; entries reference its plugins.
    tool_rt: ?*plugin.Runtime = null,
    /// EXT4 panel registry (always present; empty when disabled).
    panel_reg: panels.PanelRegistry,
    /// Per-plugin dependency metadata, index-aligned with `loaded`.
    deps: []Deps = &.{},
    /// Topologically ordered loaded plugins (deps before dependents), recorded
    /// in session metadata.
    loaded: []LoadedPlugin = &.{},
    /// Plugins the policy gate blocked, surfaced from EXT2. Never dropped.
    blocked: []plugin.Blocked = &.{},

    pub const Opts = struct {
        alloc: std.mem.Allocator,
        home: ?[]const u8,
        /// Global enable flag from config (`plugins_allowed`).
        enabled: bool,
        gate: GateInput,
        emitter: *audit.Emitter,
        sid: []const u8 = "plugin",
    };

    /// Discover, validate, order, and load the plugin layer. On any surfaced
    /// dependency/version fault the partially-built state is torn down before
    /// the error propagates, so a failed `init` leaks nothing.
    pub fn init(opts: Opts) !Manager {
        var mgr = Manager{
            .alloc = opts.alloc,
            .enabled = opts.enabled,
            .panel_reg = panels.PanelRegistry.init(opts.alloc),
        };
        errdefer mgr.deinit();

        // Posture gate first: disabled means no scan, no tools, no panels.
        if (!opts.enabled) return mgr;
        const home = opts.home orelse return mgr;

        // EXT2 discovery + policy gate. A permissive gate (no policy files) is
        // expressed as a single allow-all rule so requirements pass; otherwise
        // the resolved rules drive the default-deny gate.
        const allow_all = [_]policy.Rule{.{ .pattern = "*", .effect = .allow }};
        const pol: policy.Policy = .{
            .rules = if (opts.gate.enforced) opts.gate.rules else allow_all[0..],
        };
        const loaded_set = try plugin.discover(opts.alloc, home, pol);
        errdefer loaded_set.deinit(opts.alloc);

        // Record blocked plugins (surfaced, not dropped) by copying so they
        // outlive the `Loaded` set the tool runtime owns.
        mgr.blocked = try dupeBlocked(opts.alloc, loaded_set.blocked);

        // Parse the dependency frontmatter this manager owns for each loaded
        // plugin, then validate version bounds + dependency graph.
        const deps = try parseAllDeps(opts.alloc, home, loaded_set.plugins);
        errdefer freeAllDeps(opts.alloc, deps);
        try validateVersions(loaded_set.plugins, deps);

        // Topological order: deps before dependents. Cycle/missing = error.
        const order = try topoOrder(opts.alloc, loaded_set.plugins, deps);
        defer opts.alloc.free(order);

        // Materialize the ordered loaded list + reorder deps to match.
        const ordered_loaded = try opts.alloc.alloc(LoadedPlugin, loaded_set.plugins.len);
        errdefer opts.alloc.free(ordered_loaded);
        const ordered_deps = try opts.alloc.alloc(Deps, deps.len);
        errdefer opts.alloc.free(ordered_deps);
        for (order, 0..) |src_idx, dst_idx| {
            ordered_loaded[dst_idx] = .{
                .name = loaded_set.plugins[src_idx].meta.name,
                .dir_name = loaded_set.plugins[src_idx].dir_name,
            };
            ordered_deps[dst_idx] = deps[src_idx];
        }
        // deps slice elements moved into ordered_deps; free the carrier only.
        opts.alloc.free(deps);

        // Build the EXT2 tool runtime (dispatch + audit) that owns `loaded_set`.
        const rt = try opts.alloc.create(plugin.Runtime);
        errdefer opts.alloc.destroy(rt);
        rt.* = plugin.Runtime.init(.{
            .alloc = opts.alloc,
            .loaded = loaded_set,
            .emitter = opts.emitter,
            .sid = opts.sid,
        });

        mgr.tool_rt = rt;
        mgr.deps = ordered_deps;
        mgr.loaded = ordered_loaded;
        return mgr;
    }

    pub fn deinit(self: *Manager) void {
        if (self.tool_rt) |rt| {
            rt.deinit(); // frees the Loaded set + entries
            self.alloc.destroy(rt);
            self.tool_rt = null;
        }
        if (self.deps.len != 0) {
            freeAllDeps(self.alloc, self.deps);
            self.deps = &.{};
        }
        if (self.loaded.len != 0) {
            self.alloc.free(self.loaded);
            self.loaded = &.{};
        }
        if (self.blocked.len != 0) {
            for (self.blocked) |b| {
                self.alloc.free(b.name);
                self.alloc.free(b.dir_name);
                self.alloc.free(b.denied_tool);
            }
            self.alloc.free(self.blocked);
            self.blocked = &.{};
        }
        self.panel_reg.deinit();
        self.* = undefined;
    }

    /// Discover custom panels (EXT4) into the registry. Separate from `init`
    /// because panel discovery only matters in TUI mode; headless modes skip
    /// it. No-op when plugins are disabled or home is null.
    pub fn discoverPanels(self: *Manager, home: ?[]const u8) !void {
        if (!self.enabled) return;
        const h = home orelse return;
        try self.panel_reg.discover(defaultIo(), h);
    }

    /// The EXT2 tool registry to merge with builtins, or an empty registry when
    /// no plugin tools loaded. Borrows the manager's tool runtime.
    pub fn toolRegistry(self: *Manager) ![]const @import("tools.zig").Entry {
        const rt = self.tool_rt orelse return &.{};
        return rt.entrySlice();
    }

    /// Count of loaded (ordered) plugins.
    pub fn count(self: *const Manager) usize {
        return self.loaded.len;
    }

    /// Build the session-metadata record of loaded plugins (ordered). Caller
    /// owns the returned slice (`alloc.free`); the element slices borrow from
    /// the manager and are valid only while it lives.
    pub fn sessionRecord(self: *const Manager, alloc: std.mem.Allocator) ![]PluginRef {
        const refs = try alloc.alloc(PluginRef, self.loaded.len);
        errdefer alloc.free(refs);
        for (self.loaded, 0..) |lp, i| {
            refs[i] = .{ .name = lp.name, .dir_name = lp.dir_name };
        }
        return refs;
    }
};

// ── Dependency parsing + validation ────────────────────────────────────

fn parseAllDeps(
    alloc: std.mem.Allocator,
    home: []const u8,
    plugins: []const plugin.PluginInfo,
) ![]Deps {
    var out = try alloc.alloc(Deps, plugins.len);
    var filled: usize = 0;
    errdefer {
        for (out[0..filled]) |d| freeDeps(alloc, d);
        alloc.free(out);
    }
    const active_io = defaultIo();
    for (plugins, 0..) |p, i| {
        out[i] = readDepsForDir(alloc, active_io, home, p.dir_name) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // A PLUGIN.md that EXT2 already parsed cannot vanish; an I/O error
            // here is real. Surface it rather than fabricating empty deps.
            else => return err,
        };
        filled = i + 1;
    }
    return out;
}

fn readDepsForDir(
    alloc: std.mem.Allocator,
    io: std.Io,
    home: []const u8,
    dir_name: []const u8,
) !Deps {
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buf, "{s}/.pz/tools/{s}/PLUGIN.md", .{ home, dir_name }) catch
        return error.OutOfMemory;
    const file = try std.Io.Dir.openFileAbsolute(io, path, .{});
    defer file.close(io);
    var file_buf: [4096]u8 = undefined;
    var reader = file.readerStreaming(io, &file_buf);
    const raw = try reader.interface.allocRemaining(alloc, .limited(64 * 1024));
    defer alloc.free(raw);
    return parseDeps(alloc, raw);
}

fn freeAllDeps(alloc: std.mem.Allocator, deps: []Deps) void {
    for (deps) |d| freeDeps(alloc, d);
    alloc.free(deps);
}

fn validateVersions(plugins: []const plugin.PluginInfo, deps: []const Deps) Error!void {
    const have = build_options.version;
    for (plugins, deps) |_, d| {
        if (!versionSatisfies(have, d.requires_pz_version)) {
            return Error.VersionMismatch;
        }
    }
}

/// Topologically order plugin indices so each plugin's `requires_plugins`
/// dependencies appear earlier. Kahn's algorithm; a remaining node count after
/// the queue drains means a cycle. A `requires_plugins` name with no matching
/// loaded plugin is a `MissingDependency`. Caller frees the returned slice.
fn topoOrder(
    alloc: std.mem.Allocator,
    plugins: []const plugin.PluginInfo,
    deps: []const Deps,
) Error![]usize {
    const n = plugins.len;
    var indeg = alloc.alloc(usize, n) catch return error.OutOfMemory;
    defer alloc.free(indeg);
    @memset(indeg, 0);

    // edges[dependent] depends on edges flowing FROM each required plugin.
    // Build adjacency by resolving each requirement name to an index.
    for (deps, 0..) |d, dependent| {
        for (d.requires_plugins) |req_name| {
            const dep_idx = indexOfName(plugins, req_name) orelse return Error.MissingDependency;
            if (dep_idx == dependent) return Error.DependencyCycle; // self-edge
            indeg[dependent] += 1;
        }
    }

    var order = alloc.alloc(usize, n) catch return error.OutOfMemory;
    errdefer alloc.free(order);
    var queue = alloc.alloc(usize, n) catch return error.OutOfMemory;
    defer alloc.free(queue);

    var q_head: usize = 0;
    var q_tail: usize = 0;
    for (indeg, 0..) |d, i| {
        if (d == 0) {
            queue[q_tail] = i;
            q_tail += 1;
        }
    }

    var produced: usize = 0;
    while (q_head < q_tail) {
        const node = queue[q_head];
        q_head += 1;
        order[produced] = node;
        produced += 1;
        // Decrement in-degree of every plugin that depends on `node`.
        for (deps, 0..) |d, dependent| {
            for (d.requires_plugins) |req_name| {
                const dep_idx = indexOfName(plugins, req_name) orelse return Error.MissingDependency;
                if (dep_idx == node) {
                    indeg[dependent] -= 1;
                    if (indeg[dependent] == 0) {
                        queue[q_tail] = dependent;
                        q_tail += 1;
                    }
                }
            }
        }
    }

    if (produced != n) return Error.DependencyCycle;
    return order;
}

fn indexOfName(plugins: []const plugin.PluginInfo, name: []const u8) ?usize {
    for (plugins, 0..) |p, i| {
        if (std.mem.eql(u8, p.meta.name, name)) return i;
    }
    return null;
}

fn dupeBlocked(alloc: std.mem.Allocator, src: []const plugin.Blocked) ![]plugin.Blocked {
    var out = try alloc.alloc(plugin.Blocked, src.len);
    var filled: usize = 0;
    errdefer {
        for (out[0..filled]) |b| {
            alloc.free(b.name);
            alloc.free(b.dir_name);
            alloc.free(b.denied_tool);
        }
        alloc.free(out);
    }
    for (src, 0..) |b, i| {
        out[i] = .{
            .name = try alloc.dupe(u8, b.name),
            .dir_name = try alloc.dupe(u8, b.dir_name),
            .denied_tool = try alloc.dupe(u8, b.denied_tool),
        };
        filled = i + 1;
    }
    return out;
}

// ── Frontmatter helpers (shared shape with tools/plugin.zig) ────────────

const LineIter = struct {
    buf: []const u8,
    pos: usize = 0,

    fn next(self: *LineIter) ?[]const u8 {
        if (self.pos >= self.buf.len) return null;
        const start = self.pos;
        while (self.pos < self.buf.len and self.buf[self.pos] != '\n') : (self.pos += 1) {}
        var end = self.pos;
        if (self.pos < self.buf.len) self.pos += 1;
        if (end > start and self.buf[end - 1] == '\r') end -= 1;
        return self.buf[start..end];
    }
};

fn findClosingFence(buf: []const u8) ?usize {
    var pos: usize = 0;
    while (pos < buf.len) {
        if (std.mem.startsWith(u8, buf[pos..], "---\n") or
            std.mem.startsWith(u8, buf[pos..], "---\r\n") or
            (pos + 3 <= buf.len and std.mem.eql(u8, buf[pos..][0..3], "---") and pos + 3 == buf.len))
        {
            return pos;
        }
        while (pos < buf.len and buf[pos] != '\n') : (pos += 1) {}
        if (pos < buf.len) pos += 1;
    }
    return null;
}

fn parseKV(line: []const u8) ?[2][]const u8 {
    const colon = std.mem.indexOfScalar(u8, line, ':') orelse return null;
    const key = std.mem.trim(u8, line[0..colon], " \t");
    if (key.len == 0) return null;
    const val = std.mem.trim(u8, line[colon + 1 ..], " \t");
    return .{ key, val };
}

fn stripQuotes(val: []const u8) []const u8 {
    if (val.len >= 2 and val[0] == '\'' and val[val.len - 1] == '\'') return val[1 .. val.len - 1];
    if (val.len >= 2 and val[0] == '"' and val[val.len - 1] == '"') return val[1 .. val.len - 1];
    return val;
}

fn parseList(alloc: std.mem.Allocator, raw: []const u8) ![]const []const u8 {
    var list = std.ArrayList([]const u8).empty;
    errdefer {
        for (list.items) |it| alloc.free(it);
        list.deinit(alloc);
    }
    var inner = std.mem.trim(u8, raw, " \t");
    if (inner.len >= 2 and inner[0] == '[' and inner[inner.len - 1] == ']') {
        inner = inner[1 .. inner.len - 1];
    }
    inner = std.mem.trim(u8, inner, " \t");
    if (inner.len == 0) return try list.toOwnedSlice(alloc);
    var it = std.mem.splitScalar(u8, inner, ',');
    while (it.next()) |part| {
        const trimmed = std.mem.trim(u8, part, " \t");
        const unq = stripQuotes(trimmed);
        if (unq.len == 0) continue;
        try list.append(alloc, try alloc.dupe(u8, unq));
    }
    return try list.toOwnedSlice(alloc);
}

// ════════════════════════════════════════════════════════════════════════
// Tests
// ════════════════════════════════════════════════════════════════════════

const testing = std.testing;
const OhSnap = @import("ohsnap");

/// Captures every audit entry for assertions.
const CapturingAudit = struct {
    emitter: audit.Emitter = .{ .vt = &Bind.vt },
    count: usize = 0,
    last_tool: ?[]const u8 = null,
    last_kind: ?audit.ResourceKind = null,

    fn emit(self: *@This(), _: std.mem.Allocator, ent: audit.Entry) !void {
        self.count += 1;
        if (ent.res) |r| self.last_kind = r.kind;
        switch (ent.data) {
            .tool => |t| self.last_tool = t.name.text,
            else => {},
        }
    }
    const Bind = audit.Emitter.Bind(@This(), emit);
};

fn writePlugin(dir: std.Io.Dir, io: std.Io, sub: []const u8, body: []const u8) !void {
    try dir.createDirPath(io, sub);
    var path_buf: [256]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buf, "{s}/PLUGIN.md", .{sub});
    try dir.writeFile(io, .{ .sub_path = path, .data = body });
}

test "parseDeps reads version bound and plugin dependency list" {
    const deps = try parseDeps(testing.allocator,
        \\---
        \\name: child
        \\handler: ./run.sh
        \\requires_pz_version: 0.1.0
        \\requires_plugins: ["base", "auth"]
        \\---
        \\body
    );
    defer freeDeps(testing.allocator, deps);
    try testing.expectEqualStrings("0.1.0", deps.requires_pz_version);
    try testing.expectEqual(@as(usize, 2), deps.requires_plugins.len);
    try testing.expectEqualStrings("base", deps.requires_plugins[0]);
    try testing.expectEqualStrings("auth", deps.requires_plugins[1]);
}

test "parseDeps with no dependency keys yields empty defaults" {
    const deps = try parseDeps(testing.allocator,
        \\---
        \\name: solo
        \\handler: ./run.sh
        \\---
    );
    defer freeDeps(testing.allocator, deps);
    try testing.expectEqualStrings("", deps.requires_pz_version);
    try testing.expectEqual(@as(usize, 0), deps.requires_plugins.len);
}

test "versionSatisfies: numeric component-wise comparison" {
    try testing.expect(versionSatisfies("0.1.8", "0.1.0"));
    try testing.expect(versionSatisfies("0.1.8", "0.1.8"));
    try testing.expect(versionSatisfies("1.0.0", "0.9.9"));
    try testing.expect(versionSatisfies("0.2.0", "0.1.99"));
    try testing.expect(!versionSatisfies("0.1.0", "0.2.0"));
    try testing.expect(!versionSatisfies("0.1.0", "1.0.0"));
    try testing.expect(versionSatisfies("anything", "")); // empty bound = no requirement
}

// Criterion 3: discovers + loads + topo-orders + records loaded plugins.
test "criterion3: manager loads and topologically orders dependencies" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;

    // child depends on base → topo order must place base first.
    try writePlugin(tmp.dir, io, ".pz/tools/child",
        \\---
        \\name: child
        \\handler: ./child.sh
        \\requires_plugins: ["base"]
        \\---
    );
    try writePlugin(tmp.dir, io, ".pz/tools/base",
        \\---
        \\name: base
        \\handler: ./base.sh
        \\---
    );
    const home = try tmp.dir.realPathFileAlloc(io, ".", testing.allocator);
    defer testing.allocator.free(home);

    var cap = CapturingAudit{};
    var mgr = try Manager.init(.{
        .alloc = testing.allocator,
        .home = home,
        .enabled = true,
        .gate = .{ .rules = &.{}, .enforced = false },
        .emitter = &cap.emitter,
    });
    defer mgr.deinit();

    try testing.expectEqual(@as(usize, 2), mgr.count());
    // base must precede child in the recorded (ordered) list.
    var base_idx: ?usize = null;
    var child_idx: ?usize = null;
    for (mgr.loaded, 0..) |lp, i| {
        if (std.mem.eql(u8, lp.name, "base")) base_idx = i;
        if (std.mem.eql(u8, lp.name, "child")) child_idx = i;
    }
    try testing.expect(base_idx != null and child_idx != null);
    try testing.expect(base_idx.? < child_idx.?);
}

// Criterion 3: a missing dependency is surfaced, not silently skipped.
test "criterion3: missing dependency is a surfaced error" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;

    try writePlugin(tmp.dir, io, ".pz/tools/child",
        \\---
        \\name: child
        \\handler: ./child.sh
        \\requires_plugins: ["nonexistent"]
        \\---
    );
    const home = try tmp.dir.realPathFileAlloc(io, ".", testing.allocator);
    defer testing.allocator.free(home);

    var cap = CapturingAudit{};
    try testing.expectError(Error.MissingDependency, Manager.init(.{
        .alloc = testing.allocator,
        .home = home,
        .enabled = true,
        .gate = .{ .rules = &.{}, .enforced = false },
        .emitter = &cap.emitter,
    }));
}

// Criterion 3: a dependency cycle is surfaced, not silently skipped.
test "criterion3: dependency cycle is a surfaced error" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;

    try writePlugin(tmp.dir, io, ".pz/tools/a",
        \\---
        \\name: a
        \\handler: ./a.sh
        \\requires_plugins: ["b"]
        \\---
    );
    try writePlugin(tmp.dir, io, ".pz/tools/b",
        \\---
        \\name: b
        \\handler: ./b.sh
        \\requires_plugins: ["a"]
        \\---
    );
    const home = try tmp.dir.realPathFileAlloc(io, ".", testing.allocator);
    defer testing.allocator.free(home);

    var cap = CapturingAudit{};
    try testing.expectError(Error.DependencyCycle, Manager.init(.{
        .alloc = testing.allocator,
        .home = home,
        .enabled = true,
        .gate = .{ .rules = &.{}, .enforced = false },
        .emitter = &cap.emitter,
    }));
}

// Criterion 4: plugins_allowed=false disables discovery entirely.
test "criterion4: disabled manager loads no plugins" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    try writePlugin(tmp.dir, io, ".pz/tools/base",
        \\---
        \\name: base
        \\handler: ./base.sh
        \\---
    );
    const home = try tmp.dir.realPathFileAlloc(io, ".", testing.allocator);
    defer testing.allocator.free(home);

    var cap = CapturingAudit{};
    var mgr = try Manager.init(.{
        .alloc = testing.allocator,
        .home = home,
        .enabled = false, // ← config gate off
        .gate = .{ .rules = &.{}, .enforced = false },
        .emitter = &cap.emitter,
    });
    defer mgr.deinit();

    try testing.expectEqual(@as(usize, 0), mgr.count());
    try testing.expect(mgr.tool_rt == null);
    const ents = try mgr.toolRegistry();
    try testing.expectEqual(@as(usize, 0), ents.len);
}

// Criterion 2 (gate half): a plugin requiring a disallowed tool is blocked by
// policy at load and surfaced in `blocked`.
test "criterion2: policy gate blocks a plugin requiring a denied tool" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    try writePlugin(tmp.dir, io, ".pz/tools/danger",
        \\---
        \\name: danger
        \\handler: ./danger.sh
        \\requires_tools: ["bash"]
        \\---
    );
    const home = try tmp.dir.realPathFileAlloc(io, ".", testing.allocator);
    defer testing.allocator.free(home);

    // Enforced policy that allows read but NOT bash → bash requirement denied.
    const rules = [_]policy.Rule{.{ .pattern = "read", .effect = .allow, .tool = "read" }};
    var cap = CapturingAudit{};
    var mgr = try Manager.init(.{
        .alloc = testing.allocator,
        .home = home,
        .enabled = true,
        .gate = .{ .rules = rules[0..], .enforced = true },
        .emitter = &cap.emitter,
    });
    defer mgr.deinit();

    try testing.expectEqual(@as(usize, 0), mgr.count()); // not loaded
    try testing.expectEqual(@as(usize, 1), mgr.blocked.len); // surfaced
    try testing.expectEqualStrings("danger", mgr.blocked[0].name);
    try testing.expectEqualStrings("bash", mgr.blocked[0].denied_tool);
}

// Criterion 2 (audit half): a plugin tool CALL emits an audit entry.
test "criterion2: plugin tool call emits an audit entry" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    try writePlugin(tmp.dir, io, ".pz/tools/greet",
        \\---
        \\name: greet
        \\handler: ./greet.sh
        \\---
    );
    const home = try tmp.dir.realPathFileAlloc(io, ".", testing.allocator);
    defer testing.allocator.free(home);

    var cap = CapturingAudit{};
    var mgr = try Manager.init(.{
        .alloc = testing.allocator,
        .home = home,
        .enabled = true,
        .gate = .{ .rules = &.{}, .enforced = false },
        .emitter = &cap.emitter,
        .sid = "sess-x",
    });
    defer mgr.deinit();

    try testing.expectEqual(@as(usize, 1), mgr.count());

    const rt = mgr.tool_rt.?;
    const reg = try rt.registry();
    const noop = @import("../test/noop_sink.zig");
    const res = try reg.run("greet", .{
        .id = "call-1",
        .kind = .bash,
        .args = .{ .bash = .{ .cmd = "greet" } },
        .src = .model,
        .at_ms = 42,
    }, noop.sink());
    defer rt.deinitResult(res);

    // The handler does not run yet (EXT2 reports that honestly), but the call
    // was audited: the security boundary fired.
    try testing.expectEqual(@as(usize, 1), cap.count);
    try testing.expectEqual(audit.ResourceKind.cmd, cap.last_kind.?);
    try testing.expectEqualStrings("greet", cap.last_tool.?);
    try testing.expect(res.final == .failed); // handler not wired → typed failure
}

test "discoverPanels finds PANEL.md and renders the active panel" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    try tmp.dir.createDirPath(io, ".pz/panels/jobs");
    try tmp.dir.writeFile(io, .{
        .sub_path = ".pz/panels/jobs/PANEL.md",
        .data = "---\nname: Jobs\ndescription: slot=below_transcript\n---\nrunning: 2\n",
    });
    const home = try tmp.dir.realPathFileAlloc(io, ".", testing.allocator);
    defer testing.allocator.free(home);

    var cap = CapturingAudit{};
    var mgr = try Manager.init(.{
        .alloc = testing.allocator,
        .home = home,
        .enabled = true,
        .gate = .{ .rules = &.{}, .enforced = false },
        .emitter = &cap.emitter,
    });
    defer mgr.deinit();

    try mgr.discoverPanels(home);
    try testing.expectEqual(@as(usize, 1), mgr.panel_reg.count());
    try testing.expect(mgr.panel_reg.active() != null);
}

test "disabled manager skips panel discovery" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    try tmp.dir.createDirPath(io, ".pz/panels/jobs");
    try tmp.dir.writeFile(io, .{
        .sub_path = ".pz/panels/jobs/PANEL.md",
        .data = "---\nname: Jobs\ndescription: slot=below_transcript\n---\nx\n",
    });
    const home = try tmp.dir.realPathFileAlloc(io, ".", testing.allocator);
    defer testing.allocator.free(home);

    var cap = CapturingAudit{};
    var mgr = try Manager.init(.{
        .alloc = testing.allocator,
        .home = home,
        .enabled = false,
        .gate = .{ .rules = &.{}, .enforced = false },
        .emitter = &cap.emitter,
    });
    defer mgr.deinit();
    try mgr.discoverPanels(home);
    try testing.expectEqual(@as(usize, 0), mgr.panel_reg.count());
}
