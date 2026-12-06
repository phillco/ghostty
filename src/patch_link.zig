//! Render-time patches for `tty-action` OSC 8 links (Ghostty Phil only).
//!
//! A local TUI (`ag`) prints `ghostty-phil://tty-action?pid=…&token=<tok>`
//! links (checkboxes, choice pills) and later restyles them in place with a
//! private OSC that never touches the screen:
//!
//!     OSC 7337;patch-link;token=<tok>;text=<pct-utf8>;fg=<#RRGGBB|default>;
//!         bg=<#RRGGBB|default>;bold=<0|1>;faint=<0|1> ST
//!     OSC 7337;patch-link;token=<tok>;clear=1 ST
//!
//! Patches live in a bounded per-surface `Store` (on `renderer.State`,
//! guarded by its mutex) and are overlaid onto the renderer's copy of the
//! rows (`RenderState`) each time a row is rebuilt. The `PageList` is never
//! modified, so scrollback text, reflow, copy (`copy_nav.zig`) and the
//! viewport position are unaffected, and a patch sent before its link is
//! printed applies once the link appears. Children see
//! `GHOSTTY_PHIL_PATCH_LINK=1` (set in `termio/Exec.zig`).
const std = @import("std");
const Allocator = std.mem.Allocator;
const terminal = @import("terminal/main.zig");
const unicode = @import("unicode/main.zig");
const Screen = terminal.Screen;
const RenderState = terminal.RenderState;
const Page = terminal.Page;
const hyperlink = @import("terminal/hyperlink.zig");
const style = @import("terminal/style.zig");

const log = std.log.scoped(.patch_link);

/// The OSC number and verb, as they start the OSC content.
pub const prefix = "7337;patch-link";

/// The store keeps at most this many tokens, evicting the oldest.
pub const max_entries = 512;

/// The longest replacement text, in cells.
pub const max_text = 64;

pub const max_token = 256;

/// A color override: an explicit RGB or the terminal default.
pub const Color = union(enum) {
    default,
    rgb: terminal.color.RGB,
};

pub const Patch = struct {
    text_buf: [max_text]u21 = undefined,
    text_len: u8 = 0,
    has_text: bool = false,
    fg: ?Color = null,
    bg: ?Color = null,
    bold: ?bool = null,
    faint: ?bool = null,

    pub fn text(self: *const Patch) ?[]const u21 {
        return if (self.has_text) self.text_buf[0..self.text_len] else null;
    }

    /// Codepoint for cell `offset` of a run, if this patch replaces text:
    /// the text right-padded with spaces (and truncated to the run).
    pub fn codepointAt(self: *const Patch, offset: usize) ?u21 {
        const t = self.text() orelse return null;
        return if (offset < t.len) t[offset] else ' ';
    }

    pub fn hasStyle(self: *const Patch) bool {
        return self.fg != null or self.bg != null or self.bold != null or self.faint != null;
    }

    /// Apply this patch's style fields over `base`.
    pub fn applyStyle(self: *const Patch, base: terminal.Style) terminal.Style {
        var s = base;
        if (self.fg) |c| s.fg_color = styleColor(c);
        if (self.bg) |c| s.bg_color = styleColor(c);
        if (self.bold) |v| s.flags.bold = v;
        if (self.faint) |v| s.flags.faint = v;
        return s;
    }

    fn styleColor(c: Color) terminal.Style.Color {
        return switch (c) {
            .default => .none,
            .rgb => |rgb| .{ .rgb = rgb },
        };
    }
};

pub const Command = union(enum) {
    /// `token` borrows from the parsed content.
    set: struct { token: []const u8, patch: Patch },
    clear: []const u8,
};

/// Parse the content of an unknown OSC. Null if it isn't a patch-link
/// command or is malformed (missing/invalid token). Bad optional values are
/// dropped individually; unknown keys are ignored.
pub fn parse(content: []const u8) ?Command {
    if (!std.mem.startsWith(u8, content, prefix)) return null;
    const rest = content[prefix.len..];
    if (rest.len > 0 and rest[0] != ';') return null;

    var token: ?[]const u8 = null;
    var clear = false;
    var patch: Patch = .{};
    var it = std.mem.splitScalar(u8, rest, ';');
    _ = it.next(); // empty segment before the first ';'
    while (it.next()) |item| {
        const eq = std.mem.indexOfScalar(u8, item, '=') orelse continue;
        const key = item[0..eq];
        const value = item[eq + 1 ..];
        if (std.mem.eql(u8, key, "token")) {
            token = value;
        } else if (std.mem.eql(u8, key, "clear")) {
            clear = std.mem.eql(u8, value, "1");
        } else if (std.mem.eql(u8, key, "text")) {
            if (!decodeText(value, &patch)) log.debug("patch-link: dropping invalid text", .{});
        } else if (std.mem.eql(u8, key, "fg")) {
            patch.fg = parseColor(value);
        } else if (std.mem.eql(u8, key, "bg")) {
            patch.bg = parseColor(value);
        } else if (std.mem.eql(u8, key, "bold")) {
            patch.bold = parseBool(value);
        } else if (std.mem.eql(u8, key, "faint")) {
            patch.faint = parseBool(value);
        }
    }

    const tok = token orelse return null;
    if (!isValidToken(tok)) return null;
    if (clear) return .{ .clear = tok };
    return .{ .set = .{ .token = tok, .patch = patch } };
}

/// Tokens are 1–256 of `[A-Za-z0-9._:-]` (see TTYAction.swift).
pub fn isValidToken(token: []const u8) bool {
    if (token.len == 0 or token.len > max_token) return false;
    for (token) |b| switch (b) {
        'A'...'Z', 'a'...'z', '0'...'9', '.', '_', ':', '-' => {},
        else => return false,
    };
    return true;
}

fn parseBool(v: []const u8) ?bool {
    if (std.mem.eql(u8, v, "1")) return true;
    if (std.mem.eql(u8, v, "0")) return false;
    return null;
}

fn parseColor(v: []const u8) ?Color {
    if (std.mem.eql(u8, v, "default")) return .default;
    if (v.len != 7 or v[0] != '#') return null;
    const n = std.fmt.parseInt(u24, v[1..], 16) catch return null;
    return .{ .rgb = .{ .r = @truncate(n >> 16), .g = @truncate(n >> 8), .b = @truncate(n) } };
}

/// Percent-decode `value` into `patch.text`. Every codepoint must be a
/// single-width, non-control character; otherwise the text is dropped.
fn decodeText(value: []const u8, patch: *Patch) bool {
    var bytes: [max_text * 4]u8 = undefined;
    var n: usize = 0;
    var i: usize = 0;
    while (i < value.len) : (n += 1) {
        if (n >= bytes.len) return false;
        if (value[i] == '%') {
            if (i + 3 > value.len) return false;
            bytes[n] = std.fmt.parseInt(u8, value[i + 1 .. i + 3], 16) catch return false;
            i += 3;
        } else {
            bytes[n] = value[i];
            i += 1;
        }
    }

    const view = std.unicode.Utf8View.init(bytes[0..n]) catch return false;
    var cps = view.iterator();
    var len: usize = 0;
    while (cps.nextCodepoint()) |cp| {
        if (len >= max_text) return false;
        if (cp < 0x20 or (cp >= 0x7F and cp < 0xA0)) return false;
        if (unicode.codepointWidth(cp) != 1) return false;
        patch.text_buf[len] = cp;
        len += 1;
    }
    patch.text_len = @intCast(len);
    patch.has_text = true;
    return true;
}

/// The token of a `<ghostty-phil|ghostty-phil-test>://tty-action?…` URI.
pub fn actionToken(uri: []const u8) ?[]const u8 {
    const rest = actionQuery(uri) orelse return null;
    var it = std.mem.splitScalar(u8, rest, '&');
    while (it.next()) |item| {
        if (std.mem.startsWith(u8, item, "token=")) return item["token=".len..];
    }
    return null;
}

/// True for any `tty-action` URI in one of our schemes.
pub fn isActionUri(uri: []const u8) bool {
    return actionQuery(uri) != null;
}

fn actionQuery(uri: []const u8) ?[]const u8 {
    const schemes = [_][]const u8{ "ghostty-phil://", "ghostty-phil-test://" };
    for (schemes) |scheme| {
        if (uri.len < scheme.len or !std.ascii.eqlIgnoreCase(uri[0..scheme.len], scheme)) continue;
        const after = uri[scheme.len..];
        const host = "tty-action";
        if (after.len < host.len or !std.ascii.eqlIgnoreCase(after[0..host.len], host)) return null;
        const tail = after[host.len..];
        if (std.mem.startsWith(u8, tail, "?")) return tail[1..];
        if (std.mem.startsWith(u8, tail, "/?")) return tail[2..];
        return if (tail.len == 0 or std.mem.eql(u8, tail, "/")) "" else null;
    }
    return null;
}

/// Bounded token → patch map, oldest first. Guarded by the renderer mutex.
pub const Store = struct {
    map: std.StringArrayHashMapUnmanaged(Patch) = .empty,

    pub fn deinit(self: *Store, alloc: Allocator) void {
        for (self.map.keys()) |k| alloc.free(k);
        self.map.deinit(alloc);
    }

    pub fn count(self: *const Store) usize {
        return self.map.count();
    }

    pub fn get(self: *const Store, token: []const u8) ?*const Patch {
        return self.map.getPtr(token);
    }

    /// Insert or replace (refreshing recency), evicting the oldest entry
    /// when full.
    pub fn put(self: *Store, alloc: Allocator, token: []const u8, patch: Patch) Allocator.Error!void {
        if (self.map.getIndex(token)) |idx| {
            const key = self.map.keys()[idx];
            self.map.orderedRemoveAt(idx);
            self.map.putAssumeCapacity(key, patch);
            return;
        }
        if (self.map.count() >= max_entries) {
            alloc.free(self.map.keys()[0]);
            self.map.orderedRemoveAt(0);
        }
        const key = try alloc.dupe(u8, token);
        errdefer alloc.free(key);
        try self.map.put(alloc, key, patch);
    }

    pub fn remove(self: *Store, alloc: Allocator, token: []const u8) bool {
        const idx = self.map.getIndex(token) orelse return false;
        alloc.free(self.map.keys()[idx]);
        self.map.orderedRemoveAt(idx);
        return true;
    }
};

/// Apply a parsed command to `store` and mark the visible rows showing
/// `token` dirty so the renderer rebuilds them. Caller holds the renderer
/// mutex. Never moves the viewport or cursor.
pub fn handle(store: *Store, alloc: Allocator, screen: *Screen, cmd: Command) void {
    const token = switch (cmd) {
        .set => |s| s.token,
        .clear => |t| t,
    };
    switch (cmd) {
        .set => |s| {
            // A full store evicts its oldest token: redraw that one too, so
            // it reverts on screen just like a clear.
            if (store.count() >= max_entries and store.get(s.token) == null) {
                markTokenRowsDirty(screen, store.map.keys()[0]);
            }
            store.put(alloc, s.token, s.patch) catch |err| {
                log.warn("patch-link: store failed err={}", .{err});
                return;
            };
        },
        .clear => |t| if (!store.remove(alloc, t)) return,
    }
    markTokenRowsDirty(screen, token);
}

/// Mark viewport rows holding a `tty-action` link with `token` dirty.
pub fn markTokenRowsDirty(screen: *Screen, token: []const u8) void {
    const top = screen.pages.getTopLeft(.viewport);
    const bot = top.down(screen.pages.rows - 1);
    var it = top.rowIterator(.right_down, bot);
    while (it.next()) |pin| {
        const row = pin.rowAndCell().row;
        if (!row.hyperlink or row.dirty) continue;
        const page = pin.node.page();
        for (page.getCells(row)) |*cell| {
            if (!cell.hyperlink) continue;
            const uri = cellUri(page, cell) orelse continue;
            const t = actionToken(uri) orelse continue;
            if (std.mem.eql(u8, t, token)) {
                row.dirty = true;
                break;
            }
        }
    }
}

fn cellUri(page: *const Page, cell: *const terminal.page.Cell) ?[]const u8 {
    const id = page.lookupHyperlink(cell) orelse return null;
    return page.hyperlink_set.get(page.memory, id).uri.slice(page.memory);
}

/// Find patched cells in the rows `state` rebuilt (its dirty rows; rows it
/// didn't rebuild still hold last frame's overlay). Run under the renderer
/// mutex right after `beginUpdate`, since it reads link URIs from the
/// terminal pages. The result is self-contained; pass it to `apply`.
pub fn collect(
    alloc: Allocator,
    state: *const RenderState,
    store: *const Store,
) Allocator.Error![]const Resolved {
    if (store.count() == 0) return &.{};

    var result: std.ArrayList(Resolved) = .empty;
    errdefer result.deinit(alloc);

    const row_data = state.row_data.slice();
    const range = state.rowDataRange();
    for (range.start..range.end) |y| {
        if (!row_data.items(.dirty)[y]) continue;
        if (!row_data.items(.raw)[y].hyperlink) continue;
        const pin = row_data.items(.pin)[y];
        const page = pin.node.page();
        const page_cells = page.getCells(page.getRow(pin.y));
        const raws = row_data.items(.cells)[y].items(.raw);

        var run_id: ?hyperlink.Id = null;
        var run_patch: ?*const Patch = null;
        var offset: usize = 0;
        for (raws, 0..) |raw, x| {
            if (!raw.hyperlink or x >= page_cells.len) {
                run_id = null;
                continue;
            }
            const id = page.lookupHyperlink(&page_cells[x]) orelse {
                run_id = null;
                continue;
            };
            if (run_id == null or run_id.? != id) {
                run_id = id;
                // A link soft-wrapped onto this row continues its text.
                offset = if (x == 0) wrappedOffset(pin, id) else 0;
                const uri = page.hyperlink_set.get(page.memory, id).uri.slice(page.memory);
                run_patch = if (actionToken(uri)) |t| store.get(t) else null;
            } else offset += 1;

            const p = run_patch orelse continue;
            // Wide characters and their spacers keep their glyph: replacing
            // them with narrow text would change the layout.
            const cp: ?u21 = if (raw.wide == .narrow) p.codepointAt(offset) else null;
            if (cp == null and !p.hasStyle()) continue;
            try result.append(alloc, .{
                .row = y,
                .x = @intCast(x),
                .codepoint = cp,
                .style = if (p.hasStyle()) p.* else null,
            });
        }
    }
    return result.toOwnedSlice(alloc);
}

/// How many cells of the link with `id` at the start of the row at `pin`
/// precede it on soft-wrapped rows above. Capped at `max_text`, past which
/// any patch text is all padding anyway.
fn wrappedOffset(pin: terminal.Pin, id: hyperlink.Id) usize {
    var total: usize = 0;
    var cur = pin;
    var cur_id = id;
    while (total < max_text) {
        if (!cur.rowAndCell().row.wrap_continuation) break;
        const prev = cur.up(1) orelse break;
        const cur_page = cur.node.page();
        const link = cur_page.hyperlink_set.get(cur_page.memory, cur_id);
        const prev_page = prev.node.page();
        const cells = prev_page.getCells(prev.rowAndCell().row);

        // Count the link's cells at the end of the previous row.
        var n: usize = 0;
        var prev_id: ?hyperlink.Id = null;
        var i = cells.len;
        while (i > 0) {
            i -= 1;
            const c = &cells[i];
            if (!c.hyperlink) break;
            const pid = prev_page.lookupHyperlink(c) orelse break;
            if (prev_id) |want| {
                if (pid != want) break;
            } else {
                const other = prev_page.hyperlink_set.get(prev_page.memory, pid);
                if (!link.eql(cur_page.memory, other, prev_page.memory)) break;
                prev_id = pid;
            }
            n += 1;
        }
        total += n;
        // The link began within that row: done.
        if (n == 0 or n < cells.len) break;
        cur = prev;
        cur_id = prev_id.?;
    }
    return @min(total, max_text);
}

/// A patched cell, self-contained so it survives releasing the mutex.
pub const Resolved = struct {
    row: usize,
    x: terminal.size.CellCountInt,
    codepoint: ?u21,
    style: ?Patch,
};

/// Overlay `cells` onto `state`. Call after `endUpdate` (which fills cell
/// styles) and before the renderer reads the rows. Touches only the render
/// state's own copies; a later rebuild of the row restores the original.
pub fn apply(state: *RenderState, cells: []const Resolved) void {
    if (cells.len == 0) return;
    const row_data = state.row_data.slice();
    const row_cells = row_data.items(.cells);
    const row_applied = row_data.items(.applied_styles);
    for (cells) |c| {
        if (c.row >= row_cells.len) continue;
        const slice = row_cells[c.row].slice();
        if (c.x >= slice.len) continue;
        const raw = &slice.items(.raw)[c.x];
        if (c.codepoint) |cp| {
            raw.content_tag = .codepoint;
            raw.content = .{ .codepoint = .{ .data = cp } };
        }
        if (c.style) |p| {
            const styles = slice.items(.style);
            const base: terminal.Style = if (raw.hasStyling()) styles[c.x] else .{};
            styles[c.x] = p.applyStyle(base);
            // A distinct non-default id per column: the cell now has its
            // own style, and neighbors never share it (the shaper's run
            // breaking compares ids first).
            raw.style_id = std.math.maxInt(style.Id) - c.x;
            // The cached style runs no longer describe this row, so the
            // next rebuild must refill (and so restore) it.
            row_applied[c.row].clearRetainingCapacity();
        }
    }
}

// Tests

const testing = std.testing;

test "parse set with all fields" {
    const cmd = parse("7337;patch-link;token=cb.1:a-b_c;text=%E2%98%91;fg=#00ff80;bg=default;bold=1;faint=0").?;
    const s = cmd.set;
    try testing.expectEqualStrings("cb.1:a-b_c", s.token);
    try testing.expectEqualSlices(u21, &.{0x2611}, s.patch.text().?);
    try testing.expectEqual(Color{ .rgb = .{ .r = 0, .g = 0xff, .b = 0x80 } }, s.patch.fg.?);
    try testing.expectEqual(Color.default, s.patch.bg.?);
    try testing.expectEqual(true, s.patch.bold.?);
    try testing.expectEqual(false, s.patch.faint.?);
}

test "parse clear and omitted fields" {
    try testing.expectEqualStrings("t1", parse("7337;patch-link;token=t1;clear=1").?.clear);
    const s = parse("7337;patch-link;token=t1").?.set;
    try testing.expect(s.patch.text() == null);
    try testing.expect(!s.patch.hasStyle());
    // clear=0 is a set.
    try testing.expect(parse("7337;patch-link;token=t1;clear=0").? == .set);
}

test "parse rejects bad tokens and other commands" {
    try testing.expect(parse("7337;patch-link;text=x") == null);
    try testing.expect(parse("7337;patch-link;token=") == null);
    try testing.expect(parse("7337;patch-link;token=a/b") == null);
    try testing.expect(parse("7337;patch-link;token=a b") == null);
    try testing.expect(parse("7337;patch-linkx;token=a") == null);
    try testing.expect(parse("7338;patch-link;token=a") == null);
    try testing.expect(parse("7337;other;token=a") == null);
    const a257: [257]u8 = @splat('a');
    try testing.expect(parse("7337;patch-link;token=" ++ a257) == null);
    try testing.expect(parse("7337;patch-link;token=" ++ a257[0..256]) != null);
}

test "parse drops malformed values but keeps the rest" {
    const s = parse("7337;patch-link;token=t;fg=#12345;bg=red;bold=2;faint=1;junk;zz=1;text=%E2%98").?.set;
    try testing.expect(s.patch.fg == null);
    try testing.expect(s.patch.bg == null);
    try testing.expect(s.patch.bold == null);
    try testing.expectEqual(true, s.patch.faint.?);
    try testing.expect(s.patch.text() == null);
}

test "parse text: pills, controls, wide and combining" {
    const pill = parse("7337;patch-link;token=t;text=%E2%9C%93Keep%20").?.set;
    try testing.expectEqualSlices(u21, &.{ 0x2713, 'K', 'e', 'e', 'p', ' ' }, pill.patch.text().?);
    // Control characters, wide (emoji), combining and bad escapes drop text.
    for ([_][]const u8{ "a%0Ab", "%7F", "%F0%9F%98%80", "e%CC%81", "%G1", "%4", "%" }) |t| {
        var buf: [64]u8 = undefined;
        const content = try std.fmt.bufPrint(&buf, "7337;patch-link;token=t;text={s}", .{t});
        try testing.expect(parse(content).?.set.patch.text() == null);
    }
    // Empty text is valid: it blanks the run.
    try testing.expectEqual(@as(usize, 0), parse("7337;patch-link;token=t;text=").?.set.patch.text().?.len);
    // Too long.
    const x65: [65]u8 = @splat('x');
    try testing.expect(parse("7337;patch-link;token=t;text=" ++ x65).?.set.patch.text() == null);
    try testing.expectEqual(@as(usize, 64), parse("7337;patch-link;token=t;text=" ++ x65[0..64]).?.set.patch.text().?.len);
}

test "actionToken" {
    try testing.expectEqualStrings("abc", actionToken("ghostty-phil://tty-action?pid=12&token=abc").?);
    try testing.expectEqualStrings("abc", actionToken("GHOSTTY-PHIL-TEST://tty-action/?token=abc&pid=1").?);
    try testing.expect(actionToken("https://tty-action?token=abc") == null);
    try testing.expect(actionToken("ghostty-phil://msg?token=abc") == null);
    try testing.expect(actionToken("ghostty-phil://copy?token=abc") == null);
    try testing.expect(actionToken("ghostty-phil://tty-actionx?token=abc") == null);
    try testing.expect(actionToken("file:///tty-action?token=abc") == null);
    try testing.expect(isActionUri("ghostty-phil://tty-action?pid=1"));
    try testing.expect(!isActionUri("ghostty-phil://msg?x=1"));
}

test "store bounded eviction and refresh" {
    const alloc = testing.allocator;
    var store: Store = .{};
    defer store.deinit(alloc);
    var buf: [16]u8 = undefined;
    for (0..max_entries) |i| try store.put(alloc, try std.fmt.bufPrint(&buf, "t{d}", .{i}), .{});
    // Refresh t0 so t1 is now the oldest.
    try store.put(alloc, "t0", .{ .bold = true });
    try store.put(alloc, "new", .{});
    try testing.expectEqual(@as(usize, max_entries), store.count());
    try testing.expect(store.get("t1") == null);
    try testing.expectEqual(true, store.get("t0").?.bold.?);
    try testing.expect(store.get("new") != null);
    try testing.expect(store.remove(alloc, "t0"));
    try testing.expect(!store.remove(alloc, "t0"));
}

const Harness = struct {
    t: terminal.Terminal,
    state: RenderState = .empty,
    store: Store = .{},

    fn init(cols: u16, rows: u16) !Harness {
        return .{ .t = try .init(testing.io, testing.allocator, .{ .cols = cols, .rows = rows }) };
    }

    fn deinit(self: *Harness) void {
        self.state.deinit(testing.allocator);
        self.store.deinit(testing.allocator);
        self.t.deinit(testing.allocator);
    }

    fn feed(self: *Harness, bytes: []const u8) !void {
        var s = self.t.vtStream();
        defer s.deinit();
        s.nextSlice(bytes);
    }

    fn osc(self: *Harness, content: []const u8) void {
        handle(&self.store, testing.allocator, self.t.screens.active, parse(content).?);
    }

    /// One renderer frame: update, overlay, and consume dirty rows.
    fn frame(self: *Harness) !void {
        const alloc = testing.allocator;
        try self.state.beginUpdate(alloc, &self.t);
        const cells = try collect(alloc, &self.state, &self.store);
        defer alloc.free(cells);
        self.state.endUpdate();
        apply(&self.state, cells);
        self.state.clean();
    }

    fn cell(self: *Harness, x: usize, y: usize) struct { cp: u21, style: terminal.Style } {
        const row = self.state.viewportStart() + y;
        const slice = self.state.row_data.items(.cells)[row].slice();
        const raw = slice.items(.raw)[x];
        return .{ .cp = raw.codepoint(), .style = if (raw.hasStyling()) slice.items(.style)[x] else .{} };
    }

    fn pageText(self: *Harness) ![]const u8 {
        return self.t.plainString(testing.allocator);
    }
};

test "overlay: checkbox glyph and fg, clear restores" {
    var h: Harness = try .init(20, 4);
    defer h.deinit();
    try h.feed("x \x1b]8;;ghostty-phil://tty-action?pid=1&token=cb1\x1b\\\xe2\x98\x90\x1b]8;;\x1b\\ y");
    try h.frame();
    try testing.expectEqual(@as(u21, 0x2610), h.cell(2, 0).cp);

    h.osc("7337;patch-link;token=cb1;text=%E2%98%91;fg=#00ff00;bold=1");
    try h.frame();
    try testing.expectEqual(@as(u21, 0x2611), h.cell(2, 0).cp);
    try testing.expectEqual(terminal.Style.Color{ .rgb = .{ .r = 0, .g = 0xff, .b = 0 } }, h.cell(2, 0).style.fg_color);
    try testing.expect(h.cell(2, 0).style.flags.bold);
    // Neighbors untouched.
    try testing.expectEqual(@as(u21, ' '), h.cell(1, 0).cp);
    try testing.expect(!h.cell(1, 0).style.flags.bold);

    // Unrelated output on the row keeps the patch.
    try h.feed("\x1b[1;10Hz");
    try h.frame();
    try testing.expectEqual(@as(u21, 0x2611), h.cell(2, 0).cp);

    // The page itself is never modified.
    {
        const text = try h.pageText();
        defer testing.allocator.free(text);
        try testing.expect(std.mem.indexOf(u8, text, "\xe2\x98\x90") != null);
        try testing.expect(std.mem.indexOf(u8, text, "\xe2\x98\x91") == null);
    }

    h.osc("7337;patch-link;token=cb1;clear=1");
    try h.frame();
    try testing.expectEqual(@as(u21, 0x2610), h.cell(2, 0).cp);
    try testing.expectEqual(terminal.Style.Color.none, h.cell(2, 0).style.fg_color);
    try testing.expect(!h.cell(2, 0).style.flags.bold);
}

test "overlay: clear restores an originally styled cell" {
    var h: Harness = try .init(20, 4);
    defer h.deinit();
    try h.feed("\x1b[31m\x1b]8;;ghostty-phil://tty-action?token=s\x1b\\AB\x1b]8;;\x1b\\CD\x1b[0m");
    try h.frame();
    h.osc("7337;patch-link;token=s;fg=#0000ff;faint=1");
    try h.frame();
    try testing.expectEqual(terminal.Style.Color{ .rgb = .{ .r = 0, .g = 0, .b = 0xff } }, h.cell(0, 0).style.fg_color);
    try testing.expect(h.cell(1, 0).style.flags.faint);
    try testing.expectEqual(terminal.Style.Color{ .palette = 1 }, h.cell(2, 0).style.fg_color);
    h.osc("7337;patch-link;token=s;clear=1");
    try h.frame();
    try testing.expectEqual(terminal.Style.Color{ .palette = 1 }, h.cell(0, 0).style.fg_color);
    try testing.expect(!h.cell(1, 0).style.flags.faint);
}

test "overlay: multi-cell pill pads and truncates without reflow" {
    var h: Harness = try .init(30, 3);
    defer h.deinit();
    try h.feed("[\x1b]8;;ghostty-phil://tty-action?token=keep\x1b\\ Keep \x1b]8;;\x1b\\]");
    try h.frame();

    h.osc("7337;patch-link;token=keep;text=%E2%9C%93K");
    try h.frame();
    const want = [_]u21{ '[', 0x2713, 'K', ' ', ' ', ' ', ' ', ']' };
    for (want, 0..) |cp, x| try testing.expectEqual(cp, h.cell(x, 0).cp);

    h.osc("7337;patch-link;token=keep;text=%E2%9C%93Keep-it-longer");
    try h.frame();
    const want2 = [_]u21{ '[', 0x2713, 'K', 'e', 'e', 'p', '-', ']' };
    for (want2, 0..) |cp, x| try testing.expectEqual(cp, h.cell(x, 0).cp);
}

test "overlay: non-tty-action links and other tokens untouched" {
    var h: Harness = try .init(40, 3);
    defer h.deinit();
    try h.feed("\x1b]8;;https://example.com/?token=a\x1b\\AA\x1b]8;;\x1b\\" ++
        "\x1b]8;;ghostty-phil://msg?token=a\x1b\\BB\x1b]8;;\x1b\\" ++
        "\x1b]8;;ghostty-phil://tty-action?token=b\x1b\\CC\x1b]8;;\x1b\\");
    try h.frame();
    h.osc("7337;patch-link;token=a;text=zz;bold=1");
    try h.frame();
    const want = "AABBCC";
    for (want, 0..) |c, x| {
        try testing.expectEqual(@as(u21, c), h.cell(x, 0).cp);
        try testing.expect(!h.cell(x, 0).style.flags.bold);
    }
}

test "overlay: patch before link is printed applies when it arrives" {
    var h: Harness = try .init(20, 3);
    defer h.deinit();
    try h.frame();
    h.osc("7337;patch-link;token=early;text=%E2%98%91");
    try h.frame();
    try h.feed("\x1b]8;;ghostty-phil://tty-action?token=early\x1b\\\xe2\x98\x90\x1b]8;;\x1b\\");
    try h.frame();
    try testing.expectEqual(@as(u21, 0x2611), h.cell(0, 0).cp);
}

test "overlay: scrollback rows patch on scroll without moving the viewport" {
    var h: Harness = try .init(10, 3);
    defer h.deinit();
    try h.feed("\x1b]8;;ghostty-phil://tty-action?token=old\x1b\\\xe2\x98\x90\x1b]8;;\x1b\\\r\n");
    for (0..10) |_| try h.feed("line\r\n");
    try h.frame();
    const before = h.t.screens.active.pages.getTopLeft(.viewport);
    const cursor = h.t.screens.active.cursor;

    h.osc("7337;patch-link;token=old;text=%E2%98%91");
    try h.frame();
    try testing.expect(before.eql(h.t.screens.active.pages.getTopLeft(.viewport)));
    try testing.expectEqual(cursor.x, h.t.screens.active.cursor.x);
    try testing.expectEqual(cursor.y, h.t.screens.active.cursor.y);

    h.t.scrollViewport(.top);
    try h.frame();
    try testing.expectEqual(@as(u21, 0x2611), h.cell(0, 0).cp);
}

test "overlay: text continues across a soft-wrapped link" {
    var h: Harness = try .init(6, 3);
    defer h.deinit();
    // ABCD starts at column 4 and wraps after two cells.
    try h.feed("1234\x1b]8;;ghostty-phil://tty-action?token=w\x1b\\ABCD\x1b]8;;\x1b\\");
    try h.frame();
    try testing.expectEqual(@as(u21, 'C'), h.cell(0, 1).cp);
    h.osc("7337;patch-link;token=w;text=WXYZ");
    try h.frame();
    try testing.expectEqual(@as(u21, 'W'), h.cell(4, 0).cp);
    try testing.expectEqual(@as(u21, 'X'), h.cell(5, 0).cp);
    try testing.expectEqual(@as(u21, 'Y'), h.cell(0, 1).cp);
    try testing.expectEqual(@as(u21, 'Z'), h.cell(1, 1).cp);
}

test "overlay: eviction reverts the evicted token on screen" {
    var h: Harness = try .init(20, 3);
    defer h.deinit();
    try h.feed("\x1b]8;;ghostty-phil://tty-action?token=first\x1b\\A\x1b]8;;\x1b\\");
    h.osc("7337;patch-link;token=first;text=Z");
    try h.frame();
    try testing.expectEqual(@as(u21, 'Z'), h.cell(0, 0).cp);
    var buf: [16]u8 = undefined;
    for (0..max_entries - 1) |i| {
        try h.store.put(testing.allocator, try std.fmt.bufPrint(&buf, "t{d}", .{i}), .{});
    }
    try testing.expectEqual(@as(usize, max_entries), h.store.count());
    try testing.expect(h.store.get("first") != null);
    h.osc("7337;patch-link;token=newest;bold=1");
    try testing.expect(h.store.get("first") == null);
    try h.frame();
    try testing.expectEqual(@as(u21, 'A'), h.cell(0, 0).cp);
}

test "overlay: empty store is a no-op" {
    var h: Harness = try .init(10, 2);
    defer h.deinit();
    try h.feed("\x1b]8;;ghostty-phil://tty-action?token=x\x1b\\ab\x1b]8;;\x1b\\");
    try h.state.beginUpdate(testing.allocator, &h.t);
    const cells = try collect(testing.allocator, &h.state, &h.store);
    try testing.expectEqual(@as(usize, 0), cells.len);
    h.state.endUpdate();
}
