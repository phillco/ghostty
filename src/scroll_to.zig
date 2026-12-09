//! Scroll the viewport to a `tty-action` link block (Ghostty Phil only).
//!
//! When `ag` reprints scrollback (`CSI 3 J` + reprint, inside a DEC 2026
//! frame) after toggling an inline image or `<details>` block, the viewport
//! would otherwise land at the bottom. Right after the reprint it sends:
//!
//!     OSC 7337;scroll-to;token=<tok>[;margin=<n>] ST
//!
//! We find the newest block of rows carrying a `tty-action` link with
//! `token` (an image spans many rows, all linked), take its top row, and
//! put that row `margin` rows below the viewport top. If the top row is
//! already inside the active area, the viewport goes to the bottom instead,
//! so toggling something recent never pushes the composer off screen.
//! Unknown tokens are a no-op. Children see `GHOSTTY_PHIL_SCROLL_TO=1`.
const std = @import("std");
const Allocator = std.mem.Allocator;
const terminal = @import("terminal/main.zig");
const patch_link = @import("patch_link.zig");
const copy_nav = @import("copy_nav.zig");
const Screen = terminal.Screen;
const Page = terminal.Page;
const Pin = terminal.Pin;
const Node = terminal.PageList.List.Node;

/// The OSC number and verb, as they start the OSC content.
pub const prefix = "7337;scroll-to";

/// Context rows above the target are clamped to this.
pub const max_margin = 16;

/// The scan reaches back as far as msg-anchor navigation.
pub const max_pages = copy_nav.nav_max_pages;

pub const Command = struct {
    /// Borrows from the parsed content.
    token: []const u8,
    margin: u8 = 0,
};

/// Parse the content of an unknown OSC. Null if it isn't a scroll-to
/// command or its token is missing or invalid. A bad margin is ignored;
/// unknown keys are ignored.
pub fn parse(content: []const u8) ?Command {
    if (!std.mem.startsWith(u8, content, prefix)) return null;
    const rest = content[prefix.len..];
    if (rest.len > 0 and rest[0] != ';') return null;

    var token: ?[]const u8 = null;
    var margin: u8 = 0;
    var it = std.mem.splitScalar(u8, rest, ';');
    _ = it.next(); // empty segment before the first ';'
    while (it.next()) |item| {
        const eq = std.mem.indexOfScalar(u8, item, '=') orelse continue;
        const key = item[0..eq];
        const value = item[eq + 1 ..];
        if (std.mem.eql(u8, key, "token")) {
            token = value;
        } else if (std.mem.eql(u8, key, "margin")) {
            const n = std.fmt.parseUnsigned(u32, value, 10) catch |err| switch (err) {
                error.Overflow => max_margin,
                error.InvalidCharacter => continue,
            };
            margin = @intCast(@min(n, max_margin));
        }
    }

    const tok = token orelse return null;
    if (!patch_link.isValidToken(tok)) return null;
    return .{ .token = tok, .margin = margin };
}

fn rowHasToken(page: *const Page, row: *terminal.page.Row, token: []const u8) bool {
    if (!row.hyperlink) return false;
    for (page.getCells(row)) |*cell| {
        if (!cell.hyperlink) continue;
        const id = page.lookupHyperlink(cell) orelse continue;
        const uri = page.hyperlink_set.get(page.memory, id).uri.slice(page.memory);
        const t = patch_link.actionToken(uri) orelse continue;
        if (std.mem.eql(u8, t, token)) return true;
    }
    return false;
}

/// Top row of the newest contiguous block of rows linking `token`, scanning
/// up from the bottom of the screen within `max_pages`. Pages are read
/// without changing their storage.
pub fn findTop(alloc: Allocator, screen: *Screen, token: []const u8) Allocator.Error!?Pin {
    const bottom = screen.pages.getBottomRight(.screen) orelse return null;
    var top: ?Pin = null;
    var node_: ?*Node = bottom.node;
    var pages: usize = 0;
    while (node_) |node| : (node_ = node.prev) {
        pages += 1;
        // A block that runs past the budget still scrolls to what we saw.
        if (pages > max_pages) break;
        var preserved = try node.pagePreservingState(alloc);
        defer preserved.deinit();
        const page = preserved.page();
        var y: usize = if (node == bottom.node) bottom.y + 1 else page.size.rows;
        while (y > 0) {
            y -= 1;
            if (rowHasToken(page, page.getRow(y), token)) {
                top = .{ .node = node, .y = @intCast(y) };
            } else if (top != null) return top;
        }
    }
    return top;
}

/// Scroll for `cmd`. Caller holds the renderer mutex. True if the viewport
/// may have moved (the target was found).
pub fn handle(alloc: Allocator, screen: *Screen, cmd: Command) Allocator.Error!bool {
    const top = try findTop(alloc, screen, cmd.token) orelse return false;
    if (screen.pages.pointFromPin(.active, top) != null) {
        if (!screen.viewportIsBottom()) screen.scroll(.active);
        return true;
    }
    // Keep at least the target's top row on screen.
    const margin = @min(cmd.margin, screen.pages.rows -| 1);
    const target = top.up(margin) orelse screen.pages.getTopLeft(.screen);
    screen.scroll(.{ .pin = target });
    return true;
}

const testing = std.testing;

test "scroll_to: parse" {
    const c = parse("7337;scroll-to;token=img.1:a-b_c;margin=3").?;
    try testing.expectEqualStrings("img.1:a-b_c", c.token);
    try testing.expectEqual(@as(u8, 3), c.margin);

    // Order-independent, unknown keys and bare items ignored, default margin.
    const d = parse("7337;scroll-to;junk;zz=1;margin=2;token=t").?;
    try testing.expectEqualStrings("t", d.token);
    try testing.expectEqual(@as(u8, 2), d.margin);
    try testing.expectEqual(@as(u8, 0), parse("7337;scroll-to;token=t").?.margin);

    // Margin clamps; a bad margin falls back to the default.
    try testing.expectEqual(@as(u8, max_margin), parse("7337;scroll-to;token=t;margin=17").?.margin);
    try testing.expectEqual(@as(u8, max_margin), parse("7337;scroll-to;token=t;margin=99999999999999").?.margin);
    try testing.expectEqual(@as(u8, 0), parse("7337;scroll-to;token=t;margin=-1").?.margin);
    try testing.expectEqual(@as(u8, 0), parse("7337;scroll-to;token=t;margin=").?.margin);
    try testing.expectEqual(@as(u8, 0), parse("7337;scroll-to;token=t;margin=x").?.margin);

    // Bad tokens and other commands.
    try testing.expect(parse("7337;scroll-to") == null);
    try testing.expect(parse("7337;scroll-to;margin=1") == null);
    try testing.expect(parse("7337;scroll-to;token=") == null);
    try testing.expect(parse("7337;scroll-to;token=a/b") == null);
    try testing.expect(parse("7337;scroll-to;token=a b") == null);
    try testing.expect(parse("7337;scroll-tox;token=a") == null);
    try testing.expect(parse("7337;patch-link;token=a") == null);
    try testing.expect(parse("7338;scroll-to;token=a") == null);
    const a257: [257]u8 = @splat('a');
    try testing.expect(parse("7337;scroll-to;token=" ++ a257) == null);
    try testing.expect(parse("7337;scroll-to;token=" ++ a257[0..256]) != null);
}

const Harness = struct {
    t: terminal.Terminal,

    fn init(cols: u16, rows: u16) !Harness {
        return .{ .t = try .init(testing.io, testing.allocator, .{
            .cols = cols,
            .rows = rows,
            .max_scrollback_bytes = null,
        }) };
    }

    fn deinit(self: *Harness) void {
        self.t.deinit(testing.allocator);
    }

    fn feed(self: *Harness, bytes: []const u8) void {
        var s = self.t.vtStream();
        defer s.deinit();
        s.nextSlice(bytes);
    }

    fn filler(self: *Harness, n: usize) void {
        for (0..n) |_| self.feed("filler\r\n");
    }

    /// `n` rows each linking `token`, like an image's placeholder rows.
    fn block(self: *Harness, token: []const u8, n: usize) void {
        var buf: [256]u8 = undefined;
        const line = std.fmt.bufPrint(
            &buf,
            "\x1b]8;;ghostty-phil://tty-action?pid=1&token={s}\x1b\\##\x1b]8;;\x1b\\\r\n",
            .{token},
        ) catch unreachable;
        for (0..n) |_| self.feed(line);
    }

    fn osc(self: *Harness, content: []const u8) !bool {
        return handle(testing.allocator, self.t.screens.active, parse(content).?);
    }

    fn viewportTop(self: *Harness) u32 {
        const screen = self.t.screens.active;
        return screen.pages.pointFromPin(.screen, screen.pages.getTopLeft(.viewport)).?.coord().y;
    }

    fn bottom(self: *Harness) bool {
        return self.t.screens.active.viewportIsBottom();
    }
};

test "scroll_to: single-row target scrolls to top minus margin" {
    var h: Harness = try .init(20, 5);
    defer h.deinit();
    h.filler(10);
    h.block("sum", 1); // screen row 10
    h.filler(30);
    try testing.expect(try h.osc("7337;scroll-to;token=sum;margin=2"));
    try testing.expectEqual(@as(u32, 8), h.viewportTop());
    try testing.expect(!h.bottom());

    // No margin puts the row at the very top.
    try testing.expect(try h.osc("7337;scroll-to;token=sum"));
    try testing.expectEqual(@as(u32, 10), h.viewportTop());
}

test "scroll_to: multi-row target scrolls to its top row" {
    var h: Harness = try .init(20, 5);
    defer h.deinit();
    h.filler(20);
    h.block("img", 15); // screen rows 20...34
    h.filler(30);
    try testing.expect(try h.osc("7337;scroll-to;token=img;margin=1"));
    try testing.expectEqual(@as(u32, 19), h.viewportTop());
}

test "scroll_to: margin leaves the target row on a short pane" {
    var h: Harness = try .init(20, 5);
    defer h.deinit();
    h.filler(20);
    h.block("t", 1); // screen row 20
    h.filler(30);
    try testing.expect(try h.osc("7337;scroll-to;token=t;margin=5"));
    try testing.expectEqual(@as(u32, 16), h.viewportTop());
}

test "scroll_to: margin clamps at the top of scrollback" {
    var h: Harness = try .init(20, 5);
    defer h.deinit();
    h.filler(1);
    h.block("a", 2); // screen rows 1...2
    h.filler(30);
    try testing.expect(try h.osc("7337;scroll-to;token=a;margin=16"));
    try testing.expectEqual(@as(u32, 0), h.viewportTop());
}

test "scroll_to: target in the active area keeps the viewport at the bottom" {
    var h: Harness = try .init(20, 10);
    defer h.deinit();
    h.filler(40);
    h.block("near", 3);
    h.filler(2);
    try testing.expect(h.bottom());
    try testing.expect(try h.osc("7337;scroll-to;token=near;margin=4"));
    try testing.expect(h.bottom());

    // From scrolled-up history too: back to the bottom, not to the target.
    h.t.screens.active.scroll(.top);
    try testing.expect(try h.osc("7337;scroll-to;token=near"));
    try testing.expect(h.bottom());
}

test "scroll_to: a block straddling the active top scrolls to it" {
    var h: Harness = try .init(20, 5);
    defer h.deinit();
    h.filler(20);
    h.block("tall", 8); // top row scrolled off; bottom rows still active
    try testing.expect(try h.osc("7337;scroll-to;token=tall"));
    try testing.expectEqual(@as(u32, 20), h.viewportTop());
    try testing.expect(!h.bottom());
}

test "scroll_to: missing token is a no-op" {
    var h: Harness = try .init(20, 5);
    defer h.deinit();
    h.block("x", 2);
    h.filler(30);
    h.t.screens.active.scroll(.{ .delta_row = -7 });
    const before = h.viewportTop();
    try testing.expect(!try h.osc("7337;scroll-to;token=nope"));
    try testing.expectEqual(before, h.viewportTop());
    try testing.expect(!try h.osc("7337;scroll-to;token=x2"));

    // A non-tty-action link with the same token doesn't count.
    h.feed("\x1b]8;;https://e.com/?token=web\x1b\\w\x1b]8;;\x1b\\\r\n");
    try testing.expect(!try h.osc("7337;scroll-to;token=web"));
}

test "scroll_to: newest occurrence wins" {
    var h: Harness = try .init(20, 5);
    defer h.deinit();
    h.filler(5);
    h.block("dup", 3); // rows 5...7
    h.filler(10);
    h.block("dup", 4); // rows 18...21
    h.block("other", 1); // row 22: an adjacent different token ends the block
    h.filler(30);
    try testing.expect(try h.osc("7337;scroll-to;token=dup"));
    try testing.expectEqual(@as(u32, 18), h.viewportTop());
}

test "scroll_to: inside a DEC 2026 frame after a scrollback reprint" {
    var h: Harness = try .init(20, 5);
    defer h.deinit();
    h.filler(10);
    h.block("img", 6);
    h.filler(30);
    h.t.screens.active.scroll(.{ .row = 12 });

    // ag's redraw: sync on, clear scrollback and screen, reprint, scroll-to.
    h.feed("\x1b[?2026h\x1b[3J\x1b[H\x1b[2J");
    try testing.expect(h.t.modes.get(.synchronized_output));
    h.filler(10);
    h.block("img", 9); // the toggled image grew: rows 10...18
    h.filler(30);
    try testing.expect(try h.osc("7337;scroll-to;token=img;margin=1"));
    h.feed("\x1b[?2026l");
    try testing.expect(!h.t.modes.get(.synchronized_output));
    try testing.expectEqual(@as(u32, 9), h.viewportTop());

    // Later output keeps the viewport where scroll-to put it.
    h.filler(3);
    try testing.expectEqual(@as(u32, 9), h.viewportTop());
}

test "scroll_to: reads compressed history without decompressing it" {
    var h: Harness = try .init(80, 5);
    defer h.deinit();
    h.block("old", 2);
    for (0..5000) |_| h.feed("filler line\r\n");
    const screen = h.t.screens.active;
    if (screen.pages.compress(.drain) == .unsupported) return error.SkipZigTest;
    const before = compressedPages(screen);
    try testing.expect(before > 0);
    try testing.expect(!try h.osc("7337;scroll-to;token=missing"));
    try testing.expectEqual(before, compressedPages(screen));
}

fn compressedPages(screen: *Screen) usize {
    var n: usize = 0;
    var it = screen.pages.pages.first;
    while (it) |node| : (it = node.next) {
        if (node.storage() == .compressed) n += 1;
    }
    return n;
}
