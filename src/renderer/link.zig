const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const oni = @import("oniguruma");
const inputpkg = @import("../input.zig");
const terminal = @import("../terminal/main.zig");
const point = terminal.point;
const Screen = terminal.Screen;
const Terminal = terminal.Terminal;
const patch_link = @import("../patch_link.zig");

const log = std.log.scoped(.renderer_link);

/// Link decoration tracks hover separately from persistent visibility.
pub const Highlight = enum {
    normal,
    hover,

    /// A hovered `tty-action` link (checkbox, chip): the renderer tints it
    /// instead of underlining it.
    action_hover,

    pub fn underline(
        self: Highlight,
        base: terminal.Attribute.Underline,
        always: bool,
    ) terminal.Attribute.Underline {
        if (self == .action_hover) return base;
        if (self == .hover and (always or base == .single)) return .double;
        return if (base == .none) .single else base;
    }
};

pub const CellMap = std.AutoArrayHashMapUnmanaged(point.Coordinate, Highlight);

/// Background of a hovered `tty-action` link: `bg` mixed a little toward
/// `fg`, so it reads as a soft highlight on dark and light themes alike.
pub fn actionHoverTint(bg: terminal.color.RGB, fg: terminal.color.RGB) terminal.color.RGB {
    const weight = 40; // of 255
    const mix = struct {
        fn mix(a: u8, b: u8) u8 {
            const v = @as(u16, a) * (255 - weight) + @as(u16, b) * weight;
            return @intCast((v + 127) / 255);
        }
    }.mix;
    return .{ .r = mix(bg.r, fg.r), .g = mix(bg.g, fg.g), .b = mix(bg.b, fg.b) };
}

/// Invalidate cached GPU rows when link decoration changes, including wrapped
/// matches whose continuation rows were not changed by terminal output.
pub fn updateDirtyRows(
    alloc: Allocator,
    previous: *CellMap,
    current: *const CellMap,
    state: *terminal.RenderState,
) !void {
    var changed = false;
    for (previous.keys(), previous.values()) |pt, value| {
        if (current.get(pt) == value) continue;
        if (pt.y < state.rows) state.row_data.items(.dirty)[state.viewportStart() + pt.y] = true;
        changed = true;
    }
    for (current.keys(), current.values()) |pt, value| {
        if (previous.get(pt) == value) continue;
        if (pt.y < state.rows) state.row_data.items(.dirty)[state.viewportStart() + pt.y] = true;
        changed = true;
    }
    if (!changed) return;
    if (state.dirty == .false) state.dirty = .partial;
    const copy = try current.clone(alloc);
    previous.deinit(alloc);
    previous.* = copy;
}

/// Must run before the terminal can mutate, just like RenderState.linkCells.
pub fn osc8CellMap(
    alloc: Allocator,
    state: *const terminal.RenderState,
    mouse_viewport: ?point.Coordinate,
    always: bool,
    enabled: bool,
) !CellMap {
    var result: CellMap = .empty;
    errdefer result.deinit(alloc);
    if (!enabled) return result;

    if (mouse_viewport) |vp| {
        var hovered = try state.linkCells(alloc, vp);
        defer hovered.deinit(alloc);
        const highlight: Highlight = if (hovered.count() > 0 and
            isActionCell(state, state.viewportStart() + vp.y, vp.x))
            .action_hover
        else
            .hover;
        const start = state.viewportStart();
        const row_cells = state.row_data.items(.cells);
        for (hovered.keys()) |pt| {
            // Kitty image cells stay clickable but are never decorated:
            // their fg/underline colors encode image/placement IDs.
            const raw = row_cells[start + pt.y].items(.raw)[pt.x];
            if (isKittyPlaceholder(raw)) continue;
            try result.put(alloc, pt, highlight);
        }
    }

    if (always) {
        const start = state.viewportStart();
        const row_data = state.row_data.slice();
        const rows = row_data.items(.cells)[start..][0..state.rows];
        for (rows, 0..) |cells, y| {
            // `tty-action` links are controls, not URLs: never underlined.
            // Classify once per run of the same link.
            var prev_id: ?terminal.size.HyperlinkCountInt = null;
            var prev_action = false;
            for (cells.items(.raw), 0..) |cell, x| {
                if (!cell.hyperlink) continue;
                const id = cellLinkId(state, start + y, x);
                if (id == null or id != prev_id) {
                    prev_id = id;
                    prev_action = isActionCell(state, start + y, x);
                }
                if (prev_action) continue;
                if (isKittyPlaceholder(cell)) continue;
                const entry = try result.getOrPut(alloc, .{ .x = @intCast(x), .y = @intCast(y) });
                if (!entry.found_existing) entry.value_ptr.* = .normal;
            }
        }
    }
    return result;
}

/// True if a cell is a Kitty Unicode placeholder (an inline image cell).
/// Link decoration skips these: an underline or hover tint would paint
/// over the image in its ID-encoding colors.
pub fn isKittyPlaceholder(cell: terminal.page.Cell) bool {
    return cell.codepoint() == terminal.kitty.graphics.unicode.placeholder;
}

/// The page hyperlink id of a render-state cell. Terminal must be locked.
fn cellLinkId(state: *const terminal.RenderState, row: usize, x: usize) ?terminal.size.HyperlinkCountInt {
    const pin = state.row_data.items(.pin)[row];
    const page = pin.node.page();
    const rac = page.getRowAndCell(x, pin.y);
    if (!rac.cell.hyperlink) return null;
    return page.lookupHyperlink(rac.cell);
}

/// True if a render-state cell is part of a `tty-action` OSC 8 link.
/// Terminal must be locked.
fn isActionCell(state: *const terminal.RenderState, row: usize, x: usize) bool {
    const pin = state.row_data.items(.pin)[row];
    const page = pin.node.page();
    const rac = page.getRowAndCell(x, pin.y);
    if (!rac.cell.hyperlink) return false;
    const id = page.lookupHyperlink(rac.cell) orelse return false;
    const uri = page.hyperlink_set.get(page.memory, id).uri.slice(page.memory);
    return patch_link.isActionUri(uri);
}

/// The link configuration needed for renderers.
pub const Link = struct {
    /// The regular expression to match the link against.
    regex: oni.Regex,

    /// The situations in which the link should be highlighted.
    highlight: inputpkg.Link.Highlight,

    pub fn deinit(self: *Link) void {
        self.regex.deinit();
    }

    /// Returns true if this link's highlight condition matches the given mouse state.
    fn active(
        self: *const Link,
        mouse_viewport: ?point.Coordinate,
        mouse_mods: inputpkg.Mods,
        always: bool,
    ) bool {
        return switch (self.highlight) {
            .always => true,
            .always_mods => |v| mouse_mods.equal(v),
            .hover => always or mouse_viewport != null,
            .hover_mods => |v| (always or mouse_viewport != null) and mouse_mods.equal(v),
        };
    }
};

/// A set of links. This provides a higher level API for renderers
/// to match against a viewport and determine if cells are part of
/// a link.
pub const Set = struct {
    links: []Link,
    always: bool = false,

    /// Returns the slice of links from the configuration.
    pub fn fromConfig(
        alloc: Allocator,
        config: []const inputpkg.Link,
    ) !Set {
        var links: std.ArrayList(Link) = .empty;
        defer links.deinit(alloc);

        for (config) |link| {
            var regex = try link.oniRegex();
            errdefer regex.deinit();
            try links.append(alloc, .{
                .regex = regex,
                .highlight = link.highlight,
            });
        }

        return .{ .links = try links.toOwnedSlice(alloc) };
    }

    pub fn deinit(self: *Set, alloc: Allocator) void {
        for (self.links) |*link| link.deinit();
        alloc.free(self.links);
    }

    /// Fills matches with the matches from regex link matches.
    pub fn renderCellMap(
        self: *const Set,
        alloc: Allocator,
        result: *CellMap,
        render_state: *const terminal.RenderState,
        mouse_viewport: ?point.Coordinate,
        mouse_mods: inputpkg.Mods,
    ) !void {
        // Fast path, not very likely since we have default links.
        if (self.links.len == 0) return;

        // Determine if any links are active before building the string and
        // byte-to-cell map. Those buffers scale with viewport size and this
        // function runs during frame updates, so avoid allocating them when
        // the current mouse/modifier state can't highlight any regex links.
        for (self.links) |*link| {
            if (link.active(mouse_viewport, mouse_mods, self.always)) break;
        } else return;

        // Convert our render state to a string + byte map.
        var builder: std.Io.Writer.Allocating = .init(alloc);
        defer builder.deinit();
        var map: terminal.RenderState.StringMap = .empty;
        defer map.deinit(alloc);
        try render_state.string(&builder.writer, .{
            .alloc = alloc,
            .map = &map,
        });

        const str = builder.writer.buffered();

        // Go through each link and see if we have any matches.
        for (self.links) |*link| {
            if (!link.active(mouse_viewport, mouse_mods, self.always)) continue;

            var offset: usize = 0;
            while (offset < str.len) {
                var region = link.regex.search(
                    str[offset..],
                    .{},
                ) catch |err| switch (err) {
                    error.Mismatch => break,
                    else => return err,
                };
                defer region.deinit();

                // We have a match!
                const offset_start: usize = @intCast(region.starts()[0]);
                const offset_end: usize = @intCast(region.ends()[0]);
                const start = offset + offset_start;
                const end = offset + offset_end;

                // Empty matches cannot decorate a cell and must still advance.
                // Skip UTF-8 continuation bytes before searching again.
                if (start == end) {
                    offset = end + 1;
                    while (offset < str.len and str[offset] & 0xC0 == 0x80) offset += 1;
                    continue;
                }

                // Increment our offset by the number of bytes in the match.
                // We defer this so that we can return the match before
                // modifying the offset.
                defer offset = end;

                const hovered = if (mouse_viewport) |vp| hovered: {
                    for (map.items[start..end]) |pt| {
                        if (pt.eql(vp)) break :hovered true;
                    }
                    break :hovered false;
                } else false;

                switch (link.highlight) {
                    .always, .always_mods => {},
                    .hover, .hover_mods => if (!self.always and !hovered) continue,
                }

                // Preserve hover emphasis if another matcher overlaps this one.
                for (map.items[start..end]) |pt| {
                    const entry = try result.getOrPut(alloc, pt);
                    if (!entry.found_existing or
                        (hovered and entry.value_ptr.* != .action_hover))
                    {
                        entry.value_ptr.* = if (hovered) .hover else .normal;
                    }
                }
            }
        }
    }
};

test "renderCellMap" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var t: terminal.Terminal = try .init(testing.io, alloc, .{
        .cols = 5,
        .rows = 3,
    });
    defer t.deinit(alloc);

    var s = t.vtStream();
    defer s.deinit();
    const str = "1ABCD2EFGH\r\n3IJKL";
    s.nextSlice(str);

    var state: terminal.RenderState = .empty;
    defer state.deinit(alloc);
    try state.update(alloc, &t);

    // Get a set
    var set = try Set.fromConfig(alloc, &.{
        .{
            .regex = "AB",
            .action = .{ .open = {} },
            .highlight = .{ .always = {} },
        },

        .{
            .regex = "EF",
            .action = .{ .open = {} },
            .highlight = .{ .always = {} },
        },
    });
    defer set.deinit(alloc);

    // Get our matches
    var result: CellMap = .empty;
    defer result.deinit(alloc);
    try set.renderCellMap(
        alloc,
        &result,
        &state,
        null,
        .{},
    );
    try testing.expect(!result.contains(.{ .x = 0, .y = 0 }));
    try testing.expect(result.contains(.{ .x = 1, .y = 0 }));
    try testing.expect(result.contains(.{ .x = 2, .y = 0 }));
    try testing.expect(!result.contains(.{ .x = 3, .y = 0 }));
    try testing.expect(result.contains(.{ .x = 1, .y = 1 }));
    try testing.expect(!result.contains(.{ .x = 1, .y = 2 }));
}

test "renderCellMap hover links" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var t: terminal.Terminal = try .init(testing.io, alloc, .{
        .cols = 5,
        .rows = 3,
    });
    defer t.deinit(alloc);

    var s = t.vtStream();
    defer s.deinit();
    const str = "1ABCD2EFGH\r\n3IJKL";
    s.nextSlice(str);

    var state: terminal.RenderState = .empty;
    defer state.deinit(alloc);
    try state.update(alloc, &t);

    // Get a set
    var set = try Set.fromConfig(alloc, &.{
        .{
            .regex = "AB",
            .action = .{ .open = {} },
            .highlight = .{ .hover = {} },
        },

        .{
            .regex = "EF",
            .action = .{ .open = {} },
            .highlight = .{ .always = {} },
        },
    });
    defer set.deinit(alloc);

    // Not hovering over the first link
    {
        var result: CellMap = .empty;
        defer result.deinit(alloc);
        try set.renderCellMap(
            alloc,
            &result,
            &state,
            null,
            .{},
        );

        // Test our matches
        try testing.expect(!result.contains(.{ .x = 0, .y = 0 }));
        try testing.expect(!result.contains(.{ .x = 1, .y = 0 }));
        try testing.expect(!result.contains(.{ .x = 2, .y = 0 }));
        try testing.expect(!result.contains(.{ .x = 3, .y = 0 }));
        try testing.expect(result.contains(.{ .x = 1, .y = 1 }));
        try testing.expect(!result.contains(.{ .x = 1, .y = 2 }));
    }

    // Hovering over the first link
    {
        var result: CellMap = .empty;
        defer result.deinit(alloc);
        try set.renderCellMap(
            alloc,
            &result,
            &state,
            .{ .x = 1, .y = 0 },
            .{},
        );

        // Test our matches
        try testing.expect(!result.contains(.{ .x = 0, .y = 0 }));
        try testing.expect(result.contains(.{ .x = 1, .y = 0 }));
        try testing.expect(result.contains(.{ .x = 2, .y = 0 }));
        try testing.expect(!result.contains(.{ .x = 3, .y = 0 }));
        try testing.expect(result.contains(.{ .x = 1, .y = 1 }));
        try testing.expect(!result.contains(.{ .x = 1, .y = 2 }));
    }
}

test "renderCellMap inactive links don't allocate" {
    const testing = std.testing;
    const alloc = testing.allocator;
    const io = testing.io;

    var t: terminal.Terminal = try .init(io, alloc, .{
        .cols = 5,
        .rows = 3,
    });
    defer t.deinit(alloc);

    var s = t.vtStream();
    defer s.deinit();
    const str = "1ABCD2EFGH\r\n3IJKL";
    s.nextSlice(str);

    var state: terminal.RenderState = .empty;
    defer state.deinit(alloc);
    try state.update(alloc, &t);

    var set = try Set.fromConfig(alloc, &.{
        .{
            .regex = "AB",
            .action = .{ .open = {} },
            .highlight = .{ .hover = {} },
        },

        .{
            .regex = "EF",
            .action = .{ .open = {} },
            .highlight = .{ .always_mods = .{ .ctrl = true } },
        },

        .{
            .regex = "IJ",
            .action = .{ .open = {} },
            .highlight = .{ .hover_mods = .{ .shift = true } },
        },
    });
    defer set.deinit(alloc);

    var failing = std.testing.FailingAllocator.init(
        alloc,
        .{ .fail_index = 0 },
    );
    const failing_alloc = failing.allocator();

    var result: CellMap = .empty;
    defer result.deinit(failing_alloc);
    try set.renderCellMap(
        failing_alloc,
        &result,
        &state,
        null,
        .{},
    );

    try testing.expectEqual(@as(usize, 0), result.count());
}

test "renderCellMap mods no match" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var t: terminal.Terminal = try .init(testing.io, alloc, .{
        .cols = 5,
        .rows = 3,
    });
    defer t.deinit(alloc);

    var s = t.vtStream();
    defer s.deinit();
    const str = "1ABCD2EFGH\r\n3IJKL";
    s.nextSlice(str);

    var state: terminal.RenderState = .empty;
    defer state.deinit(alloc);
    try state.update(alloc, &t);

    // Get a set
    var set = try Set.fromConfig(alloc, &.{
        .{
            .regex = "AB",
            .action = .{ .open = {} },
            .highlight = .{ .always = {} },
        },

        .{
            .regex = "EF",
            .action = .{ .open = {} },
            .highlight = .{ .always_mods = .{ .ctrl = true } },
        },
    });
    defer set.deinit(alloc);

    // Get our matches
    var result: CellMap = .empty;
    defer result.deinit(alloc);
    try set.renderCellMap(
        alloc,
        &result,
        &state,
        null,
        .{},
    );

    // Test our matches
    try testing.expect(!result.contains(.{ .x = 0, .y = 0 }));
    try testing.expect(result.contains(.{ .x = 1, .y = 0 }));
    try testing.expect(result.contains(.{ .x = 2, .y = 0 }));
    try testing.expect(!result.contains(.{ .x = 3, .y = 0 }));
    try testing.expect(!result.contains(.{ .x = 1, .y = 1 }));
    try testing.expect(!result.contains(.{ .x = 1, .y = 2 }));
}

test "link underline strength preserves application decorations" {
    const testing = std.testing;
    try testing.expectEqual(.single, Highlight.normal.underline(.none, true));
    try testing.expectEqual(.single, Highlight.hover.underline(.none, false));
    try testing.expectEqual(.double, Highlight.hover.underline(.none, true));
    try testing.expectEqual(.double, Highlight.hover.underline(.single, false));
    try testing.expectEqual(.double, Highlight.normal.underline(.double, true));
    try testing.expectEqual(.curly, Highlight.hover.underline(.curly, false));
}

test "renderCellMap always underlines with hover emphasis" {
    const testing = std.testing;
    const alloc = testing.allocator;
    var t: Terminal = try .init(testing.io, alloc, .{ .cols = 5, .rows = 3 });
    defer t.deinit(alloc);
    var stream = t.vtStream();
    defer stream.deinit();
    // AB wraps across the first two rows.
    stream.nextSlice("1234AB xy");
    var state: terminal.RenderState = .empty;
    defer state.deinit(alloc);
    try state.update(alloc, &t);
    var set = try Set.fromConfig(alloc, &.{
        .{ .regex = "AB", .action = .open, .highlight = .hover },
        .{ .regex = "xy", .action = .open, .highlight = .{ .hover_mods = .{ .ctrl = true } } },
    });
    defer set.deinit(alloc);
    set.always = true;

    var result: CellMap = .empty;
    defer result.deinit(alloc);
    try set.renderCellMap(alloc, &result, &state, null, .{});
    try testing.expectEqual(2, result.count());
    try testing.expectEqual(.normal, result.get(.{ .x = 4, .y = 0 }).?);
    try testing.expectEqual(.normal, result.get(.{ .x = 0, .y = 1 }).?);

    result.clearRetainingCapacity();
    try set.renderCellMap(alloc, &result, &state, .{ .x = 0, .y = 1 }, .{});
    try testing.expectEqual(.hover, result.get(.{ .x = 4, .y = 0 }).?);
    try testing.expectEqual(.hover, result.get(.{ .x = 0, .y = 1 }).?);

    result.clearRetainingCapacity();
    try set.renderCellMap(alloc, &result, &state, null, .{ .ctrl = true });
    try testing.expectEqual(4, result.count());
    try testing.expectEqual(.normal, result.get(.{ .x = 2, .y = 1 }).?);
}

test "renderCellMap empty matches advance over UTF-8" {
    const testing = std.testing;
    const alloc = testing.allocator;
    var t: Terminal = try .init(testing.io, alloc, .{ .cols = 5, .rows = 1 });
    defer t.deinit(alloc);
    var stream = t.vtStream();
    defer stream.deinit();
    stream.nextSlice("éAB");
    var state: terminal.RenderState = .empty;
    defer state.deinit(alloc);
    try state.update(alloc, &t);
    var set = try Set.fromConfig(alloc, &.{
        .{ .regex = "(?=.)|$", .action = .open, .highlight = .always },
    });
    defer set.deinit(alloc);
    var result: CellMap = .empty;
    defer result.deinit(alloc);
    try set.renderCellMap(alloc, &result, &state, null, .{});
    try testing.expectEqual(0, result.count());
}

test "osc8CellMap always hover and disabled" {
    const testing = std.testing;
    const alloc = testing.allocator;
    var t: Terminal = try .init(testing.io, alloc, .{ .cols = 20, .rows = 2 });
    defer t.deinit(alloc);
    var stream = t.vtStream();
    defer stream.deinit();
    stream.nextSlice("\x1b]8;;https://example.com\x1b\\ONE\x1b]8;;\x1b\\ ");
    stream.nextSlice("\x1b]8;;https://example.org\x1b\\TWO\x1b]8;;\x1b\\");
    var state: terminal.RenderState = .empty;
    defer state.deinit(alloc);
    try state.update(alloc, &t);

    var idle = try osc8CellMap(alloc, &state, null, false, true);
    defer idle.deinit(alloc);
    try testing.expectEqual(0, idle.count());
    var hovered = try osc8CellMap(alloc, &state, .{ .x = 0, .y = 0 }, false, true);
    defer hovered.deinit(alloc);
    try testing.expectEqual(3, hovered.count());
    try testing.expectEqual(.hover, hovered.get(.{ .x = 0, .y = 0 }).?);
    var always = try osc8CellMap(alloc, &state, .{ .x = 0, .y = 0 }, true, true);
    defer always.deinit(alloc);
    try testing.expectEqual(6, always.count());
    try testing.expectEqual(.hover, always.get(.{ .x = 2, .y = 0 }).?);
    try testing.expectEqual(.normal, always.get(.{ .x = 4, .y = 0 }).?);
    var disabled = try osc8CellMap(alloc, &state, .{ .x = 0, .y = 0 }, true, false);
    defer disabled.deinit(alloc);
    try testing.expectEqual(0, disabled.count());
}

test "link decoration changes invalidate unchanged continuation rows" {
    const testing = std.testing;
    const alloc = testing.allocator;
    var t: Terminal = try .init(testing.io, alloc, .{ .cols = 5, .rows = 3 });
    defer t.deinit(alloc);
    var state: terminal.RenderState = .empty;
    defer state.deinit(alloc);
    state.overscan_request = .{ .above = 1 };
    try state.update(alloc, &t);
    state.clean();
    var previous: CellMap = .empty;
    defer previous.deinit(alloc);
    var current: CellMap = .empty;
    defer current.deinit(alloc);
    try current.put(alloc, .{ .x = 4, .y = 0 }, .normal);
    try current.put(alloc, .{ .x = 0, .y = 1 }, .normal);
    try updateDirtyRows(alloc, &previous, &current, &state);
    try testing.expectEqual(.partial, state.dirty);
    const dirty = state.row_data.items(.dirty)[state.viewportStart()..][0..state.rows];
    try testing.expect(dirty[0] and dirty[1] and !dirty[2]);
    state.clean();
    try updateDirtyRows(alloc, &previous, &current, &state);
    try testing.expectEqual(.false, state.dirty);
    // Breaking the URL must clear both rows, even if only its first row changed.
    current.clearRetainingCapacity();
    try updateDirtyRows(alloc, &previous, &current, &state);
    try testing.expect(dirty[0] and dirty[1] and !dirty[2]);
    state.clean();
    try current.put(alloc, .{ .x = 0, .y = 1 }, .hover);
    try updateDirtyRows(alloc, &previous, &current, &state);
    state.clean();
    try current.put(alloc, .{ .x = 0, .y = 1 }, .normal);
    try updateDirtyRows(alloc, &previous, &current, &state);
    try testing.expect(!dirty[0] and dirty[1] and !dirty[2]);
}

test "tty-action links: action hover, no always underline, plain URLs unchanged" {
    const testing = std.testing;
    const alloc = testing.allocator;
    var t: Terminal = try .init(testing.io, alloc, .{ .cols = 20, .rows = 2 });
    defer t.deinit(alloc);
    var stream = t.vtStream();
    defer stream.deinit();
    stream.nextSlice("\x1b]8;;ghostty-phil://tty-action?pid=1&token=cb\x1b\\AB\x1b]8;;\x1b\\ ");
    stream.nextSlice("\x1b]8;;https://example.org\x1b\\URL\x1b]8;;\x1b\\");
    var state: terminal.RenderState = .empty;
    defer state.deinit(alloc);
    try state.update(alloc, &t);

    // Hovering the action link classifies it, and always-underline skips it.
    var action = try osc8CellMap(alloc, &state, .{ .x = 1, .y = 0 }, true, true);
    defer action.deinit(alloc);
    try testing.expectEqual(.action_hover, action.get(.{ .x = 0, .y = 0 }).?);
    try testing.expectEqual(.action_hover, action.get(.{ .x = 1, .y = 0 }).?);
    try testing.expectEqual(.normal, action.get(.{ .x = 3, .y = 0 }).?);

    var idle = try osc8CellMap(alloc, &state, null, true, true);
    defer idle.deinit(alloc);
    try testing.expectEqual(3, idle.count());
    try testing.expectEqual(null, idle.get(.{ .x = 0, .y = 0 }));

    // Hovering a normal URL still underlines.
    var url = try osc8CellMap(alloc, &state, .{ .x = 4, .y = 0 }, false, true);
    defer url.deinit(alloc);
    try testing.expectEqual(.hover, url.get(.{ .x = 4, .y = 0 }).?);

    // Action hover never adds or strengthens an underline.
    try testing.expectEqual(.none, Highlight.action_hover.underline(.none, true));
    try testing.expectEqual(.single, Highlight.action_hover.underline(.single, true));
    try testing.expectEqual(.curly, Highlight.action_hover.underline(.curly, false));

    const tint = actionHoverTint(.{ .r = 0, .g = 0, .b = 0 }, .{ .r = 255, .g = 255, .b = 255 });
    try testing.expect(tint.r > 0 and tint.r < 64);
    try testing.expectEqual(terminal.color.RGB{ .r = 9, .g = 9, .b = 9 }, actionHoverTint(.{ .r = 9, .g = 9, .b = 9 }, .{ .r = 9, .g = 9, .b = 9 }));
}

test "osc8CellMap excludes overscan and preserves viewport coordinates" {
    const testing = std.testing;
    const alloc = testing.allocator;
    var t: Terminal = try .init(testing.io, alloc, .{
        .cols = 10,
        .rows = 2,
        .max_scrollback_bytes = 10000,
    });
    defer t.deinit(alloc);
    var stream = t.vtStream();
    defer stream.deinit();
    stream.nextSlice("\x1b]8;;https://example.com\x1b\\OLD\x1b]8;;\x1b\\\r\n");
    stream.nextSlice("\x1b]8;;https://example.org\x1b\\NEW\x1b]8;;\x1b\\\r\n");
    var state: terminal.RenderState = .empty;
    defer state.deinit(alloc);
    state.overscan_request = .{ .above = 1 };
    try state.update(alloc, &t);
    try testing.expectEqual(1, state.overscan.above);
    var result = try osc8CellMap(alloc, &state, .{ .x = 0, .y = 0 }, true, true);
    defer result.deinit(alloc);
    try testing.expectEqual(3, result.count());
    try testing.expectEqual(.hover, result.get(.{ .x = 0, .y = 0 }).?);
    try testing.expectEqual(null, result.get(.{ .x = 0, .y = 1 }));
}

test "osc8CellMap skips Kitty placeholder cells per cell in hover and always passes" {
    const testing = std.testing;
    const alloc = testing.allocator;
    var t: Terminal = try .init(testing.io, alloc, .{ .cols = 20, .rows = 2 });
    defer t.deinit(alloc);
    var stream = t.vtStream();
    defer stream.deinit();
    // One hyperlink spanning text, two image cells, then more text.
    stream.nextSlice("\x1b]8;id=img;file:///tmp/a.png\x1b\\AB");
    stream.nextSlice("\x1b[38;2;0;0;7m\u{10EEEE}\u{0305}\u{0305}\u{10EEEE}\u{0305}\u{030D}\x1b[0m");
    stream.nextSlice("CD\x1b]8;;\x1b\\");
    var state: terminal.RenderState = .empty;
    defer state.deinit(alloc);
    try state.update(alloc, &t);

    // Hovering an image cell still decorates the link's text cells only.
    var hovered = try osc8CellMap(alloc, &state, .{ .x = 2, .y = 0 }, false, true);
    defer hovered.deinit(alloc);
    try testing.expectEqual(4, hovered.count());
    try testing.expectEqual(.hover, hovered.get(.{ .x = 0, .y = 0 }).?);
    try testing.expectEqual(null, hovered.get(.{ .x = 2, .y = 0 }));
    try testing.expectEqual(null, hovered.get(.{ .x = 3, .y = 0 }));
    try testing.expectEqual(.hover, hovered.get(.{ .x = 4, .y = 0 }).?);

    var always = try osc8CellMap(alloc, &state, null, true, true);
    defer always.deinit(alloc);
    try testing.expectEqual(4, always.count());
    try testing.expectEqual(null, always.get(.{ .x = 2, .y = 0 }));
    try testing.expectEqual(null, always.get(.{ .x = 3, .y = 0 }));
    try testing.expectEqual(.normal, always.get(.{ .x = 5, .y = 0 }).?);
}

test "osc8CellMap: tty-action image cells get no action hover tint" {
    const testing = std.testing;
    const alloc = testing.allocator;
    var t: Terminal = try .init(testing.io, alloc, .{ .cols = 20, .rows = 2 });
    defer t.deinit(alloc);
    var stream = t.vtStream();
    defer stream.deinit();
    stream.nextSlice("\x1b]8;;ghostty-phil://tty-action?pid=1&token=cb\x1b\\");
    stream.nextSlice("\x1b[38;2;0;0;7m\u{10EEEE}\u{0305}\u{0305}\x1b[0mX\x1b]8;;\x1b\\");
    var state: terminal.RenderState = .empty;
    defer state.deinit(alloc);
    try state.update(alloc, &t);
    var hovered = try osc8CellMap(alloc, &state, .{ .x = 0, .y = 0 }, true, true);
    defer hovered.deinit(alloc);
    try testing.expectEqual(1, hovered.count());
    try testing.expectEqual(.action_hover, hovered.get(.{ .x = 1, .y = 0 }).?);
}
