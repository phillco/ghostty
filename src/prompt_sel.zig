//! Native composer selection for `ag` (Ghostty Phil only).
//!
//! `ag` owns the canonical selection inside its composer while Ghostty keeps
//! drawing it as a real `screen.selection`. At the end of each frame (inside
//! its DEC 2026 sync) `ag` sends:
//!
//!     OSC 7337;prompt-sel;frame=F;rows=N;col=C;ack=A;ag=E[;sel=ar,ac,fr,fc] ST
//!     OSC 7337;prompt-sel;off ST
//!
//! Rows/cols in `sel` are 1-based, relative to the cursor's prompt row (the
//! 133;A pin), anchor first. Ghostty answers terminal-side events on the pty
//! with private CSIs (see `encode`):
//!
//!     CSI ? 7337 ; 0 ; seq p                          clear / terminal took it
//!     CSI ? 7337 ; 1 ; seq ; frame ; ar ; ac ; fr ; fc p   mouse selection
//!     CSI ? 7337 ; 2 ; seq p                          select all
//!     CSI ? 7337 ; 3 ; seq ; frame ; row ; col p      shift+click
//!
//! Every terminal event bumps `term_seq`. A frame can't change selection
//! ownership or endpoints until it acknowledges the latest event
//! (`ack == term_seq`). Even a stale frame re-pins the existing composer
//! selection to the new prompt row, so output above the composer can't drag
//! that selection up the screen while an acknowledgement is pending.
//!
//! State lives on `renderer.State` and is guarded by its mutex. Children see
//! `GHOSTTY_PHIL_PROMPT_SEL=1` (set in `termio/Exec.zig`).
const std = @import("std");
const terminal = @import("terminal/main.zig");
const Screen = terminal.Screen;
const Pin = terminal.Pin;
const Selection = terminal.Selection;

const log = std.log.scoped(.prompt_sel);

/// The OSC number and verb, as they start the OSC content.
pub const prefix = "7337;prompt-sel";

/// Who owns the current `screen.selection`.
pub const Owner = union(enum) {
    /// No selection, or one nobody has claimed (before arming).
    none,
    /// The current composer-relative endpoints, before translating to pins.
    composer: Sel,
    /// A native terminal selection (scrollback, status bar, rectangle, …).
    terminal,
};

/// A composer-relative selection: 1-based rows from the prompt row and
/// 1-based columns, anchor first.
pub const Sel = struct {
    ar: u16,
    ac: u16,
    fr: u16,
    fc: u16,

    /// This selection with its later end moved to the last column, past
    /// the row's last glyph, so `ag` includes that row's hard newline.
    pub fn throughLineEnd(self: Sel, cols: u16) Sel {
        var s = self;
        if (s.fr > s.ar or (s.fr == s.ar and s.fc >= s.ac)) {
            s.fc = cols;
        } else {
            s.ac = cols;
        }
        return s;
    }
};

pub const Frame = struct {
    frame: u64,
    rows: u16,
    col: u16,
    ack: u64,
    ag: u64,
    sel: ?Sel = null,
};

pub const Command = union(enum) {
    off,
    frame: Frame,
};

/// Parse the content of an unknown OSC. Null if it isn't a prompt-sel
/// command or is malformed. Unknown keys are ignored.
pub fn parse(content: []const u8) ?Command {
    if (!std.mem.startsWith(u8, content, prefix)) return null;
    const rest = content[prefix.len..];
    if (rest.len == 0 or rest[0] != ';') return null;
    if (std.mem.eql(u8, rest, ";off")) return .off;

    var frame: ?u64 = null;
    var rows: ?u16 = null;
    var col: ?u16 = null;
    var ack: ?u64 = null;
    var ag: ?u64 = null;
    var sel: ?Sel = null;
    var it = std.mem.splitScalar(u8, rest[1..], ';');
    while (it.next()) |item| {
        const eq = std.mem.indexOfScalar(u8, item, '=') orelse continue;
        const key = item[0..eq];
        const value = item[eq + 1 ..];
        if (std.mem.eql(u8, key, "frame")) {
            frame = std.fmt.parseInt(u64, value, 10) catch return null;
        } else if (std.mem.eql(u8, key, "rows")) {
            rows = std.fmt.parseInt(u16, value, 10) catch return null;
        } else if (std.mem.eql(u8, key, "col")) {
            col = std.fmt.parseInt(u16, value, 10) catch return null;
        } else if (std.mem.eql(u8, key, "ack")) {
            ack = std.fmt.parseInt(u64, value, 10) catch return null;
        } else if (std.mem.eql(u8, key, "ag")) {
            ag = std.fmt.parseInt(u64, value, 10) catch return null;
        } else if (std.mem.eql(u8, key, "sel")) {
            sel = parseSel(value) orelse return null;
        }
    }

    const f: Frame = .{
        .frame = frame orelse return null,
        .rows = rows orelse return null,
        .col = col orelse return null,
        .ack = ack orelse return null,
        .ag = ag orelse return null,
        .sel = sel,
    };
    if (f.frame == 0 or f.rows == 0 or f.col == 0) return null;
    if (f.sel) |s| if (s.ar > f.rows or s.fr > f.rows) return null;
    return .{ .frame = f };
}

fn parseSel(value: []const u8) ?Sel {
    var parts: [4]u16 = undefined;
    var it = std.mem.splitScalar(u8, value, ',');
    for (&parts) |*p| {
        p.* = std.fmt.parseInt(u16, it.next() orelse return null, 10) catch return null;
        if (p.* == 0) return null;
    }
    if (it.next() != null) return null;
    return .{ .ar = parts[0], .ac = parts[1], .fr = parts[2], .fc = parts[3] };
}

/// The reply ops Ghostty sends to `ag` (see the module doc).
pub const Reply = union(enum) {
    clear: u64,
    mouse: struct { seq: u64, frame: u64, sel: Sel },
    select_all: u64,
    shift_click: struct { seq: u64, frame: u64, row: u16, col: u16 },
};

/// Longest encoding: op 1 with two u64s and four u16s.
pub const max_reply = "\x1b[?7337;1;;;;;;p".len + 2 * 20 + 4 * 5;

pub fn encode(buf: *[max_reply]u8, reply: Reply) []const u8 {
    return switch (reply) {
        .clear => |seq| std.fmt.bufPrint(buf, "\x1b[?7337;0;{d}p", .{seq}),
        .mouse => |m| std.fmt.bufPrint(buf, "\x1b[?7337;1;{d};{d};{d};{d};{d};{d}p", .{
            m.seq, m.frame, m.sel.ar, m.sel.ac, m.sel.fr, m.sel.fc,
        }),
        .select_all => |seq| std.fmt.bufPrint(buf, "\x1b[?7337;2;{d}p", .{seq}),
        .shift_click => |s| std.fmt.bufPrint(buf, "\x1b[?7337;3;{d};{d};{d};{d}p", .{
            s.seq, s.frame, s.row, s.col,
        }),
    } catch unreachable;
}

/// A composer-relative cell: 1-based row from the prompt row, 1-based col.
pub const RelPoint = struct { row: u16, col: u16 };

pub const State = struct {
    /// True between the first frame and `off` (or a prompt/screen reset).
    armed: bool = false,
    /// The latest frame's fields.
    frame_id: u64 = 0,
    rows: u16 = 0,
    col: u16 = 0,
    /// Bumped by every terminal-side event sent to `ag`.
    term_seq: u64 = 0,
    /// The highest `ag=` applied to the screen.
    last_ag_seq: u64 = 0,
    owner: Owner = .none,
    /// The left button is down on a selection gesture; frames don't touch
    /// the selection until it's released.
    mouse_dragging: bool = false,
    /// A 133;A arrived inside a sync with no frame after it yet; if the
    /// sync ends that way, the session ends (crashed `ag`, shell prompt).
    pending_prompt_reset: bool = false,
    /// The surface was read-only when Ghostty took or cleared a composer
    /// selection; the op 0 is sent when it unlocks. Ends with the session.
    pending_clear: bool = false,
    /// Resolve the latest frame against the completed screen, not the grid
    /// at the instant the OSC arrives.
    pending_frame: ?Frame = null,

    /// True if frames are arriving and the composer region is known.
    pub fn active(self: *const State) bool {
        return self.armed and self.rows > 0;
    }

    /// Next `term_seq` for a reply.
    pub fn nextSeq(self: *State) u64 {
        self.term_seq += 1;
        return self.term_seq;
    }

    /// End the session. Returns true if the screen selection changed.
    pub fn reset(self: *State, screen: *Screen) bool {
        const owned = self.owner == .composer;
        const had = screen.selection != null;
        self.* = .{ .owner = if (owned) .none else self.owner };
        if (!owned) return false;
        screen.clearSelection();
        return had;
    }

    /// Handle a parsed command. Returns true if the screen selection changed.
    pub fn handle(self: *State, screen: *Screen, cmd: Command, sync: bool) bool {
        return switch (cmd) {
            .off => self.reset(screen),
            .frame => |f| frame: {
                self.pending_prompt_reset = false;
                if (!sync) break :frame self.applyFrame(screen, f);
                self.pending_frame = f;
                break :frame false;
            },
        };
    }

    /// A 133;A may belong to the same frame, or to the shell after ag exited.
    pub fn notePrompt(self: *State, screen: *Screen, sync: bool) bool {
        if (!self.armed and self.pending_frame == null) return false;
        if (!sync) return self.reset(screen);
        self.pending_frame = null;
        self.pending_prompt_reset = true;
        return false;
    }

    /// Complete a sync, whether closed by the child or by the timeout.
    pub fn finishSync(self: *State, screen: *Screen) bool {
        if (self.pending_prompt_reset) return self.reset(screen);
        const frame = self.pending_frame orelse return false;
        self.pending_frame = null;
        return self.applyFrame(screen, frame);
    }

    /// Apply one `ag` frame. Returns true if the screen selection changed.
    pub fn applyFrame(self: *State, screen: *Screen, f: Frame) bool {
        // A fresh session adopts `ag`'s ack: a new `ag` starts at 0, and a
        // live one re-arming after a spurious reset keeps its count.
        if (!self.armed) self.term_seq = f.ack;
        self.armed = true;
        self.frame_id = f.frame;
        self.rows = f.rows;
        self.col = f.col;

        if (self.mouse_dragging) return false;
        // A frame that hasn't seen our latest event (or one still held by a
        // read-only surface, `pending_clear`) can move the draft but can't
        // change selection intent. Ignore its sel and keep our own
        // endpoints attached to the newly painted prompt.
        if (f.ack != self.term_seq or self.pending_clear) {
            return switch (self.owner) {
                .composer => |s| self.pinSelection(screen, s) orelse false,
                .none, .terminal => false,
            };
        }

        switch (self.owner) {
            .terminal => {
                const s = f.sel orelse return false;
                if (f.ag <= self.last_ag_seq) return false;
                return self.selectComposer(screen, s, f.ag);
            },
            .composer, .none => {
                if (f.sel) |s| return self.selectComposer(screen, s, f.ag);
                self.last_ag_seq = @max(self.last_ag_seq, f.ag);
                if (self.owner != .composer) return false;
                self.owner = .none;
                const had = screen.selection != null;
                screen.clearSelection();
                return had;
            },
        }
    }

    fn selectComposer(self: *State, screen: *Screen, s: Sel, ag: u64) bool {
        const changed = self.pinSelection(screen, s) orelse return false;
        self.owner = .{ .composer = s };
        self.last_ag_seq = @max(self.last_ag_seq, ag);
        return changed;
    }

    /// Null if the selection couldn't be pinned, false if it was unchanged.
    fn pinSelection(self: *const State, screen: *Screen, s: Sel) ?bool {
        const py = promptY(screen) orelse return null;
        const start = self.pinAt(screen, py, s.ar, s.ac) orelse return null;
        const end = self.pinAt(screen, py, s.fr, s.fc) orelse return null;
        const sel = Selection.init(start, end, false);
        if (screen.selection) |prev| if (prev.eql(sel)) return false;
        screen.select(sel) catch |err| {
            log.warn("prompt-sel: select failed err={}", .{err});
            return null;
        };
        return true;
    }

    /// The pin for composer-relative `row`/`col`, clamped to the composer
    /// rows and the screen.
    fn pinAt(self: *const State, screen: *Screen, py: u32, row: u16, col: u16) ?Pin {
        const br = screen.pages.getBottomRight(.screen) orelse return null;
        const max_y = (screen.pages.pointFromPin(.screen, br) orelse return null).screen.y;
        const rel: u32 = @min(@max(row, 1), @max(self.rows, 1)) - 1;
        const y = @min(py + rel, max_y);
        const x: terminal.size.CellCountInt = @intCast(@min(@max(col, 1) - 1, screen.pages.cols - 1));
        return screen.pages.pin(.{ .screen = .{ .x = x, .y = y } });
    }

    /// The composer-relative position of `pin`, or null if it's outside
    /// the composer rows (or there's no session or prompt).
    pub fn relPoint(self: *const State, screen: *Screen, pin: Pin) ?RelPoint {
        if (!self.active()) return null;
        const py = promptY(screen) orelse return null;
        const y = (screen.pages.pointFromPin(.screen, pin) orelse return null).screen.y;
        if (y < py or y - py >= self.rows) return null;
        return .{ .row = @intCast(y - py + 1), .col = pin.x + 1 };
    }

    /// `sel` as a composer-relative selection if both ends are inside the
    /// composer rows and it isn't rectangular.
    pub fn composerSel(self: *const State, screen: *Screen, sel: Selection) ?Sel {
        if (sel.rectangle) return null;
        const a = self.relPoint(screen, sel.start()) orelse return null;
        const f = self.relPoint(screen, sel.end()) orelse return null;
        return .{ .ar = a.row, .ac = a.col, .fr = f.row, .fc = f.col };
    }
};

/// The screen row of the cursor's prompt (its 133;A row).
fn promptY(screen: *Screen) ?u32 {
    var it = screen.cursor.page_pin.promptIterator(.left_up, null);
    const p = it.next() orelse return null;
    return (screen.pages.pointFromPin(.screen, p) orelse return null).screen.y;
}

const testing = std.testing;

test "parse frames" {
    const f = parse("7337;prompt-sel;frame=3;rows=2;col=3;ack=4;ag=5").?.frame;
    try testing.expectEqual(@as(u64, 3), f.frame);
    try testing.expectEqual(@as(u16, 2), f.rows);
    try testing.expectEqual(@as(u16, 3), f.col);
    try testing.expectEqual(@as(u64, 4), f.ack);
    try testing.expectEqual(@as(u64, 5), f.ag);
    try testing.expect(f.sel == null);

    const g = parse("7337;prompt-sel;frame=1;rows=2;col=1;ack=0;ag=0;sel=2,5,1,3;x=y").?.frame;
    try testing.expectEqual(Sel{ .ar = 2, .ac = 5, .fr = 1, .fc = 3 }, g.sel.?);

    try testing.expect(parse("7337;prompt-sel;off").? == .off);
}

test "parse rejects malformed" {
    try testing.expect(parse("7337;prompt-sel") == null);
    try testing.expect(parse("7337;prompt-selx;off") == null);
    try testing.expect(parse("7337;patch-link;token=a") == null);
    try testing.expect(parse("7337;prompt-sel;frame=0;rows=1;col=1;ack=0;ag=0") == null);
    try testing.expect(parse("7337;prompt-sel;frame=1;rows=0;col=1;ack=0;ag=0") == null);
    try testing.expect(parse("7337;prompt-sel;frame=1;rows=1;col=0;ack=0;ag=0") == null);
    try testing.expect(parse("7337;prompt-sel;frame=1;rows=1;col=1;ag=0") == null);
    try testing.expect(parse("7337;prompt-sel;frame=1;rows=1;col=1;ack=x;ag=0") == null);
    try testing.expect(parse("7337;prompt-sel;frame=1;rows=1;col=1;ack=0;ag=0;sel=2,1,1,1") == null);
    try testing.expect(parse("7337;prompt-sel;frame=1;rows=1;col=1;ack=0;ag=0;sel=1,0,1,1") == null);
    try testing.expect(parse("7337;prompt-sel;frame=1;rows=1;col=1;ack=0;ag=0;sel=1,1,1") == null);
    try testing.expect(parse("7337;prompt-sel;frame=1;rows=1;col=1;ack=0;ag=0;sel=1,1,1,1,1") == null);
}

test "throughLineEnd extends the later end" {
    const fwd: Sel = .{ .ar = 1, .ac = 1, .fr = 2, .fc = 7 };
    try testing.expectEqual(Sel{ .ar = 1, .ac = 1, .fr = 2, .fc = 80 }, fwd.throughLineEnd(80));
    const back: Sel = .{ .ar = 2, .ac = 7, .fr = 1, .fc = 1 };
    try testing.expectEqual(Sel{ .ar = 2, .ac = 80, .fr = 1, .fc = 1 }, back.throughLineEnd(80));
    const one: Sel = .{ .ar = 1, .ac = 1, .fr = 1, .fc = 9 };
    try testing.expectEqual(Sel{ .ar = 1, .ac = 1, .fr = 1, .fc = 80 }, one.throughLineEnd(80));
}

test "encode" {
    var buf: [max_reply]u8 = undefined;
    try testing.expectEqualStrings("\x1b[?7337;0;7p", encode(&buf, .{ .clear = 7 }));
    try testing.expectEqualStrings("\x1b[?7337;2;8p", encode(&buf, .{ .select_all = 8 }));
    try testing.expectEqualStrings("\x1b[?7337;3;9;4;2;6p", encode(&buf, .{ .shift_click = .{
        .seq = 9,
        .frame = 4,
        .row = 2,
        .col = 6,
    } }));
    const max = std.math.maxInt(u64);
    const m16 = std.math.maxInt(u16);
    const long = encode(&buf, .{ .mouse = .{
        .seq = max,
        .frame = max,
        .sel = .{ .ar = m16, .ac = m16, .fr = m16, .fc = m16 },
    } });
    try testing.expectEqual(max_reply, long.len);
    try testing.expectEqualStrings("\x1b[?7337;1;1;2;1;3;2;4p", encode(&buf, .{ .mouse = .{
        .seq = 1,
        .frame = 2,
        .sel = .{ .ar = 1, .ac = 3, .fr = 2, .fc = 4 },
    } }));
}

/// A terminal with three lines of output, then a two-row composer prompt
/// at rows 3–4 (0-based) with the cursor on its second row.
fn testTerminal(alloc: std.mem.Allocator) !terminal.Terminal {
    var t = try terminal.Terminal.init(testing.io, alloc, .{ .cols = 10, .rows = 6 });
    errdefer t.deinit(alloc);
    for (0..3) |_| {
        try t.printString("out");
        t.carriageReturn();
        try t.linefeed();
    }
    try t.semanticPrompt(.init(.fresh_line_new_prompt));
    try t.printString("> hello");
    t.carriageReturn();
    try t.linefeed();
    try t.printString("  world");
    return t;
}

fn screenPin(screen: *Screen, x: u16, y: u32) Pin {
    return screen.pages.pin(.{ .screen = .{ .x = x, .y = y } }).?;
}

fn expectSel(screen: *Screen, sx: u16, sy: u32, ex: u16, ey: u32) !void {
    const sel = screen.selection.?;
    try testing.expect(sel.start().eql(screenPin(screen, sx, sy)));
    try testing.expect(sel.end().eql(screenPin(screen, ex, ey)));
}

test "frame selects relative to the prompt, anchor first" {
    const alloc = testing.allocator;
    var t = try testTerminal(alloc);
    defer t.deinit(alloc);
    const screen = t.screens.active;

    var st: State = .{};
    try testing.expect(st.applyFrame(screen, .{
        .frame = 1,
        .rows = 2,
        .col = 3,
        .ack = 0,
        .ag = 1,
        .sel = .{ .ar = 2, .ac = 5, .fr = 1, .fc = 3 },
    }));
    try testing.expectEqual(Sel{ .ar = 2, .ac = 5, .fr = 1, .fc = 3 }, st.owner.composer);
    try expectSel(screen, 4, 4, 2, 3);

    // The same frame again doesn't change anything.
    try testing.expect(!st.applyFrame(screen, .{
        .frame = 2,
        .rows = 2,
        .col = 3,
        .ack = 0,
        .ag = 1,
        .sel = .{ .ar = 2, .ac = 5, .fr = 1, .fc = 3 },
    }));

    // Output above the composer: the next frame re-pins to the new prompt.
    t.setCursorPos(4, 1);
    t.insertLines(1);
    t.setCursorPos(6, 3);
    try testing.expect(st.applyFrame(screen, .{
        .frame = 3,
        .rows = 2,
        .col = 3,
        .ack = 0,
        .ag = 1,
        .sel = .{ .ar = 2, .ac = 5, .fr = 1, .fc = 3 },
    }));
    try expectSel(screen, 4, 5, 2, 4);

    // A frame without a selection clears it.
    try testing.expect(st.applyFrame(screen, .{ .frame = 4, .rows = 2, .col = 3, .ack = 0, .ag = 2 }));
    try testing.expect(screen.selection == null);
    try testing.expect(st.owner == .none);
    try testing.expectEqual(@as(u64, 2), st.last_ag_seq);
}

test "frames clamp to the screen and composer" {
    const alloc = testing.allocator;
    var t = try testTerminal(alloc);
    defer t.deinit(alloc);
    const screen = t.screens.active;

    var st: State = .{};
    try testing.expect(st.applyFrame(screen, .{
        .frame = 1,
        .rows = 9,
        .col = 1,
        .ack = 0,
        .ag = 1,
        .sel = .{ .ar = 1, .ac = 500, .fr = 9, .fc = 1 },
    }));
    try expectSel(screen, 9, 3, 0, 5);
}

test "a pending read-only clear holds off ag's selection" {
    const alloc = testing.allocator;
    var t = try testTerminal(alloc);
    defer t.deinit(alloc);
    const screen = t.screens.active;

    const sel: Sel = .{ .ar = 1, .ac = 3, .fr = 1, .fc = 5 };
    var st: State = .{};
    try testing.expect(st.applyFrame(screen, .{ .frame = 1, .rows = 2, .col = 3, .ack = 0, .ag = 1, .sel = sel }));

    // A click on a read-only surface cleared it locally; op 0 is deferred.
    screen.clearSelection();
    st.owner = .none;
    st.pending_clear = true;
    try testing.expect(!st.applyFrame(screen, .{ .frame = 2, .rows = 2, .col = 3, .ack = 0, .ag = 1, .sel = sel }));
    try testing.expect(screen.selection == null);

    // Unlocked: op 0 sent (seq 1); ag's acked frame applies again.
    st.pending_clear = false;
    try testing.expectEqual(@as(u64, 1), st.nextSeq());
    try testing.expect(st.applyFrame(screen, .{ .frame = 3, .rows = 2, .col = 3, .ack = 1, .ag = 2, .sel = sel }));
    try testing.expect(screen.selection != null);
}

test "stale acks don't take ownership or change endpoints" {
    const alloc = testing.allocator;
    var t = try testTerminal(alloc);
    defer t.deinit(alloc);
    const screen = t.screens.active;

    var st: State = .{};
    _ = st.applyFrame(screen, .{ .frame = 1, .rows = 2, .col = 3, .ack = 5, .ag = 0 });
    try testing.expectEqual(@as(u64, 5), st.term_seq);

    // A terminal selection in the scrollback, reported to `ag` as seq 6.
    try screen.select(Selection.init(screenPin(screen, 0, 0), screenPin(screen, 2, 1), false));
    st.owner = .terminal;
    try testing.expectEqual(@as(u64, 6), st.nextSeq());

    // A frame from before `ag` saw it, carrying a newer selection, is ignored.
    const sel: Sel = .{ .ar = 1, .ac = 3, .fr = 1, .fc = 5 };
    try testing.expect(!st.applyFrame(screen, .{ .frame = 2, .rows = 2, .col = 3, .ack = 5, .ag = 1, .sel = sel }));
    try testing.expect(st.owner == .terminal);
    try expectSel(screen, 0, 0, 2, 1);

    // Acked, but with no new `ag` mutation: still the terminal's.
    st.last_ag_seq = 1;
    try testing.expect(!st.applyFrame(screen, .{ .frame = 3, .rows = 2, .col = 3, .ack = 6, .ag = 1, .sel = sel }));
    try testing.expect(!st.applyFrame(screen, .{ .frame = 4, .rows = 2, .col = 3, .ack = 6, .ag = 2 }));
    try expectSel(screen, 0, 0, 2, 1);

    // A newer `ag` selection (e.g. Shift+Left after the drag) takes over.
    try testing.expect(st.applyFrame(screen, .{ .frame = 5, .rows = 2, .col = 3, .ack = 6, .ag = 2, .sel = sel }));
    try testing.expectEqual(sel, st.owner.composer);
    try expectSel(screen, 2, 3, 4, 3);

    // Mid-drag frames are ignored.
    st.mouse_dragging = true;
    try testing.expect(!st.applyFrame(screen, .{ .frame = 6, .rows = 2, .col = 3, .ack = 6, .ag = 3 }));
    try testing.expect(screen.selection != null);
}

test "a stale ack re-pins the selection already on screen" {
    const alloc = testing.allocator;
    var t = try testTerminal(alloc);
    defer t.deinit(alloc);
    const screen = t.screens.active;

    const current: Sel = .{ .ar = 2, .ac = 5, .fr = 1, .fc = 3 };
    var st: State = .{};
    _ = st.applyFrame(screen, .{ .frame = 1, .rows = 2, .col = 3, .ack = 1, .ag = 1, .sel = current });
    try testing.expectEqual(@as(u64, 2), st.nextSeq());

    t.setCursorPos(4, 1);
    t.insertLines(1);
    t.setCursorPos(6, 3);
    const old: Sel = .{ .ar = 1, .ac = 2, .fr = 1, .fc = 4 };
    try testing.expect(st.applyFrame(screen, .{ .frame = 2, .rows = 2, .col = 3, .ack = 1, .ag = 1, .sel = old }));
    try expectSel(screen, 4, 5, 2, 4);
    try testing.expectEqual(current, st.owner.composer);

    try testing.expect(st.applyFrame(screen, .{ .frame = 3, .rows = 2, .col = 3, .ack = 2, .ag = 2, .sel = old }));
    try expectSel(screen, 1, 4, 3, 4);
    try testing.expectEqual(old, st.owner.composer);
}

test "synced frames use the finished grid and reset on an unmatched prompt" {
    const alloc = testing.allocator;
    var t = try terminal.Terminal.init(testing.io, alloc, .{ .cols = 10, .rows = 2 });
    defer t.deinit(alloc);
    const screen = t.screens.active;
    var st: State = .{};

    t.setCursorPos(2, 1);
    try t.semanticPrompt(.init(.fresh_line_new_prompt));
    try t.printString("hello");
    const f: Frame = .{
        .frame = 1,
        .rows = 2,
        .col = 1,
        .ack = 0,
        .ag = 1,
        .sel = .{ .ar = 1, .ac = 2, .fr = 2, .fc = 3 },
    };
    try testing.expect(!st.handle(screen, .{ .frame = f }, true));
    try testing.expect(screen.selection == null);
    try testing.expect(!st.armed);

    // The continuation didn't exist at the OSC and only becomes visible
    // when the LF scrolls the prompt from the bottom to the first live row.
    t.carriageReturn();
    try t.linefeed();
    try t.printString("world");
    try testing.expect(st.finishSync(screen));
    try expectSel(screen, 1, 1, 2, 2);
    try testing.expect(!st.finishSync(screen));

    try testing.expect(!st.notePrompt(screen, true));
    try testing.expect(!st.handle(screen, .{ .frame = f }, true));
    try testing.expect(!st.finishSync(screen));
    try testing.expect(screen.selection != null);

    try testing.expect(!st.handle(screen, .{ .frame = f }, true));
    try testing.expect(!st.notePrompt(screen, true));
    try testing.expect(st.finishSync(screen));
    try testing.expect(screen.selection == null);
    try testing.expect(!st.armed);
}

test "off and reset clear only composer selections" {
    const alloc = testing.allocator;
    var t = try testTerminal(alloc);
    defer t.deinit(alloc);
    const screen = t.screens.active;

    var st: State = .{};
    _ = st.applyFrame(screen, .{
        .frame = 1,
        .rows = 2,
        .col = 3,
        .ack = 0,
        .ag = 1,
        .sel = .{ .ar = 1, .ac = 3, .fr = 1, .fc = 5 },
    });
    try testing.expect(st.handle(screen, .off, false));
    try testing.expect(screen.selection == null);
    try testing.expect(!st.armed);
    try testing.expect(st.owner == .none);

    _ = st.applyFrame(screen, .{ .frame = 1, .rows = 2, .col = 3, .ack = 0, .ag = 0 });
    try screen.select(Selection.init(screenPin(screen, 0, 0), screenPin(screen, 2, 1), false));
    st.owner = .terminal;
    try testing.expect(!st.reset(screen));
    try testing.expect(screen.selection != null);
    try testing.expect(st.owner == .terminal);
}

test "classify selections" {
    const alloc = testing.allocator;
    var t = try testTerminal(alloc);
    defer t.deinit(alloc);
    const screen = t.screens.active;

    var st: State = .{};
    try testing.expect(st.relPoint(screen, screenPin(screen, 0, 3)) == null);
    _ = st.applyFrame(screen, .{ .frame = 1, .rows = 2, .col = 3, .ack = 0, .ag = 0 });

    try testing.expectEqual(RelPoint{ .row = 1, .col = 1 }, st.relPoint(screen, screenPin(screen, 0, 3)).?);
    try testing.expectEqual(RelPoint{ .row = 2, .col = 10 }, st.relPoint(screen, screenPin(screen, 9, 4)).?);
    try testing.expect(st.relPoint(screen, screenPin(screen, 0, 2)) == null);
    try testing.expect(st.relPoint(screen, screenPin(screen, 0, 5)) == null);

    const inside = Selection.init(screenPin(screen, 6, 4), screenPin(screen, 2, 3), false);
    try testing.expectEqual(Sel{ .ar = 2, .ac = 7, .fr = 1, .fc = 3 }, st.composerSel(screen, inside).?);
    const rect = Selection.init(screenPin(screen, 6, 4), screenPin(screen, 2, 3), true);
    try testing.expect(st.composerSel(screen, rect) == null);
    const across = Selection.init(screenPin(screen, 0, 2), screenPin(screen, 2, 3), false);
    try testing.expect(st.composerSel(screen, across) == null);
}
