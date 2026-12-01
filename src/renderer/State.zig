//! This is the render state that is given to a renderer.

const State = @This();

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Inspector = @import("../inspector/main.zig").Inspector;
const terminalpkg = @import("../terminal/main.zig");
const inputpkg = @import("../input.zig");
const renderer = @import("../renderer.zig");

/// The mutex that must be held while reading any of the data in the
/// members of this state. Note that the state itself is NOT protected
/// by the mutex and is NOT thread-safe, only the members values of the
/// state (i.e. the terminal, devmode, etc. values).
mutex: *std.Io.Mutex,

/// The terminal data.
terminal: *terminalpkg.Terminal,

/// The terminal inspector, if any. This will be null while the inspector
/// is not active and will be set when it is active.
inspector: ?*Inspector = null,

/// Dead key state. This will render the current dead key preedit text
/// over the cursor. This currently only ever renders a single codepoint.
/// Preedit can in theory be multiple codepoints long but that is left as
/// a future exercise.
preedit: ?Preedit = null,

/// Mouse state. This only contains state relevant to what renderers
/// need about the mouse.
mouse: Mouse = .{},

/// Turtle: a short label drawn over the top right corner of the terminal.
/// A program sets it with a notification titled `turtle-label`, see
/// `StreamHandler.setLabel`. Empty means there is no label.
label: Label = .{},

/// Turtle: whether the label's menu is open and which of its items the
/// pointer is over. The surface sets this as the mouse moves and clicks.
label_menu: LabelMenu = .{},

/// The number of threads currently waiting to acquire `mutex` via
/// `lockDemand`. This is not protected by the mutex; it is read by
/// hot lock/unlock loops (the IO parse thread) in `yieldToDemand` to
/// decide whether to hand the mutex off before relocking it.
demand: std.atomic.Value(u32) = .init(0),

/// Handoff generation counter. Incremented (with a futex wake) by
/// `unlockDemand` after a demanding waiter releases the mutex, so that
/// `yieldToDemand` knows the waiter had its turn.
handoff_gen: std.atomic.Value(u32) = .init(0),

/// How long `yieldToDemand` sleeps waiting for a demanding waiter to
/// take its turn before giving up. This bounds how long the IO parse
/// thread can stall if a wake is lost or the waiter is descheduled; a
/// demanding critical section (the renderer's frame snapshot) is
/// microseconds, so one millisecond is generous.
const handoff_timeout_ns = 1 * std.time.ns_per_ms;

/// Acquire `mutex` while signaling demand for it. Use this instead of
/// locking the mutex directly on threads that must not be starved by
/// a hot lock/unlock loop (the renderer's frame snapshot). Must be
/// released with `unlockDemand`; releasing with `mutex.unlock` keeps
/// the data safe but makes parked `yieldToDemand` callers wait out
/// their full timeout.
///
/// Both `std.Thread.Mutex` and os_unfair_lock are unfair: a running
/// thread that unlocks and immediately relocks beats a sleeping
/// waiter every time, because the waiter must first be woken and
/// scheduled. Under sustained pty output the IO parse thread is
/// exactly such a loop, so without this signal the renderer can
/// starve for as long as the output lasts.
pub fn lockDemand(self: *State, io: std.Io) void {
    _ = self.demand.fetchAdd(1, .monotonic);
    self.mutex.lockUncancelable(io);
    const prev = self.demand.fetchSub(1, .monotonic);
    assert(prev > 0);
}

/// Release `mutex` acquired via `lockDemand` and notify hot loops
/// parked in `yieldToDemand` that the demanding waiter had its turn.
pub fn unlockDemand(self: *State, io: std.Io) void {
    self.mutex.unlock(io);
    _ = self.handoff_gen.fetchAdd(1, .monotonic);
    io.futexWake(u32, &self.handoff_gen.raw, 1);
}

/// Called by hot lock/unlock loops between critical sections, with
/// `mutex` NOT held: if a `lockDemand` waiter exists, sleep until it
/// has acquired and released the mutex (or the timeout passes). This
/// is the handoff that unfair mutexes never do on their own.
///
/// The orderings here are all monotonic because these atomics are a
/// scheduling heuristic, not a synchronization boundary: the mutex
/// itself orders the protected data, and the timeout bounds any
/// staleness.
pub fn yieldToDemand(self: *State, io: std.Io) void {
    if (self.demand.load(.monotonic) == 0) return;

    // Snapshot the generation before rechecking demand: if the waiter
    // acquires and releases between our check and the wait below, the
    // generation no longer matches and timedWait returns immediately.
    const gen = self.handoff_gen.load(.monotonic);
    if (self.demand.load(.monotonic) == 0) return;
    io.futexWaitTimeout(
        u32,
        &self.handoff_gen.raw,
        gen,
        .{ .duration = .{ .raw = .fromNanoseconds(handoff_timeout_ns), .clock = .awake } },
    ) catch {};
}

pub const Mouse = struct {
    /// The point on the viewport where the mouse currently is. We use
    /// viewport points to avoid the complexity of mapping the mouse to
    /// the renderer state.
    point: ?terminalpkg.point.Coordinate = null,

    /// The mods that are currently active for the last mouse event.
    /// This could really just be mods in general and we probably will
    /// move it out of mouse state at some point.
    mods: inputpkg.Mods = .{},
};

/// Turtle: the state of the label's menu. See `label_menu`.
pub const LabelMenu = struct {
    open: bool = false,
    hover: ?u8 = null,
};

/// Turtle: the label in the top right corner. See `label`.
pub const Label = struct {
    /// Longer labels are cut off.
    pub const max_len = 64;

    buf: [max_len]u8 = undefined,
    len: u8 = 0,

    /// What the label offers when it is clicked. With no items the label
    /// can't be clicked.
    menu: Menu = .{},

    /// Bytes that aren't printable ASCII become `?`, so that every byte
    /// of a label is exactly one cell wide.
    pub fn init(text_: []const u8) Label {
        const trimmed = std.mem.trim(u8, text_, " ");
        const len = @min(trimmed.len, max_len);

        var result: Label = .{};
        for (trimmed[0..len], result.buf[0..len]) |src, *dst| {
            dst.* = if (std.ascii.isPrint(src)) src else '?';
        }
        result.len = @intCast(len);
        return result;
    }

    pub fn text(self: *const Label) []const u8 {
        return self.buf[0..self.len];
    }

    pub fn eql(self: *const Label, other: *const Label) bool {
        return std.mem.eql(u8, self.text(), other.text()) and
            self.menu.eql(&other.menu);
    }

    /// The cells of the first row that the label covers.
    pub const Span = struct {
        x: usize,
        width: usize,

        /// How much of the text fits.
        text_len: usize,
    };

    /// Where the label goes in a grid `cols` wide, or null if there is no
    /// label or no room for one. The label is its text with a blank cell
    /// on either side, and a marker after the text if it has a menu. It
    /// gets at most half the columns so that a narrow terminal keeps most
    /// of its first row, and loses the end of its text if that is not
    /// enough.
    pub fn span(self: *const Label, cols: usize) ?Span {
        if (self.len == 0) return null;
        const marker: usize = if (self.menu.len > 0) 2 else 0;
        const max_width = cols / 2;
        if (max_width < 3 + marker) return null;
        const text_len = @min(self.len, max_width - 2 - marker);
        const width = text_len + 2 + marker;
        return .{ .x = cols - width, .width = width, .text_len = text_len };
    }

    /// What is at a cell of the grid.
    pub const Hit = union(enum) {
        none,
        label,

        /// The menu item with this index.
        item: u8,
    };

    /// What of the label is at cell x, y. A label with no menu can't be
    /// clicked, so nothing of it is ever hit.
    pub fn hit(
        self: *const Label,
        open: bool,
        cols: usize,
        rows: usize,
        x: usize,
        y: usize,
    ) Hit {
        if (self.menu.len == 0) return .none;
        if (y == 0) {
            const label_span = self.span(cols) orelse return .none;
            return if (x >= label_span.x) .label else .none;
        }
        if (!open) return .none;
        const menu_span = self.menu.span(cols, rows) orelse return .none;
        if (x < menu_span.x or y > menu_span.count) return .none;
        return .{ .item = @intCast(y - 1) };
    }

    /// The menu that opens under a label. See `Label.menu`.
    pub const Menu = struct {
        pub const max_items = 8;

        items: [max_items]Item = undefined,
        len: u8 = 0,

        pub const Item = struct {
            pub const max_value = 32;
            pub const max_title = 48;

            value_buf: [max_value]u8 = undefined,
            value_len: u8 = 0,
            title_buf: [max_title]u8 = undefined,
            title_len: u8 = 0,

            /// What a program is told when the item is chosen.
            pub fn value(self: *const Item) []const u8 {
                return self.value_buf[0..self.value_len];
            }

            /// What the menu shows.
            pub fn title(self: *const Item) []const u8 {
                return self.title_buf[0..self.title_len];
            }
        };

        /// Parse `value=title|value=title`. An item without a title shows
        /// its value. An item is dropped if its value is too long or has
        /// anything but letters, digits and `._@+-` in it: the value is
        /// passed on to a program, and may not be able to carry anything
        /// a shell would act on.
        pub fn init(text_: []const u8) Menu {
            var result: Menu = .{};
            var it = std.mem.splitScalar(u8, text_, '|');
            while (it.next()) |part| {
                if (result.len == max_items) break;

                const eq = std.mem.indexOfScalar(u8, part, '=');
                const value_ = std.mem.trim(u8, if (eq) |i| part[0..i] else part, " ");
                const title_ = std.mem.trim(u8, if (eq) |i| part[i + 1 ..] else "", " ");
                if (value_.len == 0 or value_.len > Item.max_value) continue;
                if (!validValue(value_)) continue;

                var item: Item = .{};
                @memcpy(item.value_buf[0..value_.len], value_);
                item.value_len = @intCast(value_.len);

                const shown = if (title_.len > 0) title_ else value_;
                const shown_len = @min(shown.len, Item.max_title);
                for (shown[0..shown_len], item.title_buf[0..shown_len]) |src, *dst| {
                    dst.* = if (std.ascii.isPrint(src)) src else '?';
                }
                item.title_len = @intCast(shown_len);

                result.items[result.len] = item;
                result.len += 1;
            }
            return result;
        }

        fn validValue(value_: []const u8) bool {
            for (value_) |c| switch (c) {
                'a'...'z', 'A'...'Z', '0'...'9', '.', '_', '@', '+', '-' => {},
                else => return false,
            };
            return true;
        }

        pub fn slice(self: *const Menu) []const Item {
            return self.items[0..self.len];
        }

        pub fn eql(self: *const Menu, other: *const Menu) bool {
            if (self.len != other.len) return false;
            for (self.slice(), other.slice()) |*a, *b| {
                if (!std.mem.eql(u8, a.value(), b.value())) return false;
                if (!std.mem.eql(u8, a.title(), b.title())) return false;
            }
            return true;
        }

        /// The cells the open menu covers: `count` rows from the second
        /// row down, from column `x` to the right edge.
        pub const Span = struct {
            x: usize,
            width: usize,
            count: usize,
        };

        /// Where the open menu goes in a grid of this size, or null if
        /// there are no items or no room. Each item is its title with a
        /// blank cell on either side. Items that don't fit are left off.
        pub fn span(self: *const Menu, cols: usize, rows: usize) ?Menu.Span {
            if (self.len == 0 or rows < 2 or cols < 3) return null;
            var widest: usize = 0;
            for (self.slice()) |*item| widest = @max(widest, item.title_len);
            const width = @min(widest + 2, cols);
            return .{
                .x = cols - width,
                .width = width,
                .count = @min(self.len, rows - 1),
            };
        }
    };

    test "init keeps printable ASCII and cuts off long text" {
        const testing = std.testing;

        try testing.expectEqualStrings("a@b.c", Label.init("  a@b.c ").text());
        try testing.expectEqualStrings("", Label.init("").text());
        try testing.expectEqualStrings("a?b??", Label.init("a\x1bb\xc3\xa9").text());

        var long: [max_len + 10]u8 = undefined;
        @memset(&long, 'x');
        try testing.expectEqual(max_len, Label.init(&long).text().len);

        try testing.expect(Label.init("a").eql(&Label.init(" a")));
        try testing.expect(!Label.init("a").eql(&Label.init("b")));
    }

    test "menu items are parsed and unsafe values dropped" {
        const testing = std.testing;

        const menu: Menu = .init("work=stephen@work.example | home |rm -rf=bad|a;b=bad|");
        try testing.expectEqual(2, menu.len);
        try testing.expectEqualStrings("work", menu.items[0].value());
        try testing.expectEqualStrings("stephen@work.example", menu.items[0].title());
        try testing.expectEqualStrings("home", menu.items[1].value());
        try testing.expectEqualStrings("home", menu.items[1].title());

        try testing.expect(menu.eql(&Menu.init("work=stephen@work.example|home")));
        try testing.expect(!menu.eql(&Menu.init("work|home")));
        try testing.expectEqual(0, Menu.init("").len);
    }

    test "hit finds the label and the open menu's items" {
        const testing = std.testing;

        var label: Label = .init("me@a.example");
        // No menu, nothing to click.
        try testing.expectEqual(Hit.none, label.hit(false, 80, 24, 79, 0));

        label.menu = .init("one=first.example|two=second.example");
        // 12 of text, a blank either side and 2 for the marker.
        const label_span = label.span(80).?;
        try testing.expectEqual(64, label_span.x);
        try testing.expectEqual(Hit.label, label.hit(false, 80, 24, 64, 0));
        try testing.expectEqual(Hit.none, label.hit(false, 80, 24, 63, 0));

        // The menu only takes clicks while it is open.
        try testing.expectEqual(Hit.none, label.hit(false, 80, 24, 79, 1));
        try testing.expectEqual(Hit{ .item = 0 }, label.hit(true, 80, 24, 79, 1));
        try testing.expectEqual(Hit{ .item = 1 }, label.hit(true, 80, 24, 79, 2));
        try testing.expectEqual(Hit.none, label.hit(true, 80, 24, 79, 3));

        // "second.example" is 14 wide, so the menu starts 16 from the edge.
        try testing.expectEqual(Hit{ .item = 0 }, label.hit(true, 80, 24, 64, 1));
        try testing.expectEqual(Hit.none, label.hit(true, 80, 24, 63, 1));
    }
};

/// The pre-edit state. See Surface.preeditCallback for more information.
pub const Preedit = struct {
    /// The codepoints to render as preedit text.
    codepoints: []const Codepoint = &.{},

    /// A single codepoint to render as preedit text.
    pub const Codepoint = struct {
        codepoint: u21,
        wide: bool = false,
    };

    /// Deinit this preedit that was cre
    pub fn deinit(self: *const Preedit, alloc: Allocator) void {
        alloc.free(self.codepoints);
    }

    /// Allocate a copy of this preedit in the given allocator..
    pub fn clone(self: *const Preedit, alloc: Allocator) !Preedit {
        return .{
            .codepoints = try alloc.dupe(Codepoint, self.codepoints),
        };
    }

    /// The width in cells of all codepoints in the preedit.
    pub fn width(self: *const Preedit) usize {
        var result: usize = 0;
        for (self.codepoints) |cp| {
            result += if (cp.wide) 2 else 1;
        }

        return result;
    }

    /// Range returns the start and end x position of the preedit text
    /// along with any codepoint offset necessary to fit the preedit
    /// into the available space.
    pub fn range(
        self: *const Preedit,
        start: terminalpkg.size.CellCountInt,
        max: terminalpkg.size.CellCountInt,
    ) struct {
        start: terminalpkg.size.CellCountInt,
        end: terminalpkg.size.CellCountInt,
        cp_offset: usize,
    } {
        // If our width is greater than the number of cells we have
        // then we need to adjust our codepoint start to a point where
        // our width would be less than the number of cells we have.
        const w, const cp_offset = width: {
            // max is inclusive, so we need to add 1 to it.
            const max_width = max - start + 1;

            // Rebuild our width in reverse order. This is because we want
            // to offset by the end cells, not the start cells (if we have to).
            var w: terminalpkg.size.CellCountInt = 0;
            for (0..self.codepoints.len) |i| {
                const reverse_i = self.codepoints.len - i - 1;
                const cp = self.codepoints[reverse_i];
                w += if (cp.wide) 2 else 1;
                if (w > max_width) {
                    break :width .{ w, reverse_i };
                }
            }

            // Width fit in the max width so no offset necessary.
            break :width .{ w, 0 };
        };

        // If our preedit goes off the end of the screen, we adjust it so
        // that it shifts left.
        const end = if (w > 0) start + (w - 1) else start;
        const start_offset = if (end > max) end - max else 0;
        return .{
            .start = start -| start_offset,
            .end = end -| start_offset,
            .cp_offset = cp_offset,
        };
    }
};

const test_hangul_ga: u21 = 0xAC00; // U+AC00 HANGUL SYLLABLE GA

test "preedit range covers exact cell width" {
    const testing = std.testing;

    {
        const p: Preedit = .{
            .codepoints = &.{.{ .codepoint = 'a' }},
        };
        const range = p.range(2, 9);
        try testing.expectEqual(@as(terminalpkg.size.CellCountInt, 2), range.start);
        try testing.expectEqual(@as(terminalpkg.size.CellCountInt, 2), range.end);
        try testing.expectEqual(@as(usize, 0), range.cp_offset);
    }

    {
        const p: Preedit = .{
            .codepoints = &.{.{ .codepoint = test_hangul_ga, .wide = true }},
        };
        const range = p.range(2, 9);
        try testing.expectEqual(@as(terminalpkg.size.CellCountInt, 2), range.start);
        try testing.expectEqual(@as(terminalpkg.size.CellCountInt, 3), range.end);
        try testing.expectEqual(@as(usize, 0), range.cp_offset);
    }
}

test "preedit range shifts left at right edge" {
    const testing = std.testing;

    const p: Preedit = .{
        .codepoints = &.{.{ .codepoint = test_hangul_ga, .wide = true }},
    };
    const range = p.range(9, 9);
    try testing.expectEqual(@as(terminalpkg.size.CellCountInt, 8), range.start);
    try testing.expectEqual(@as(terminalpkg.size.CellCountInt, 9), range.end);
    try testing.expectEqual(@as(usize, 0), range.cp_offset);
}
