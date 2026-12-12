const std = @import("std");
const adw = @import("adw");
const gobject = @import("gobject");
const gtk = @import("gtk");

const gresource = @import("../build/gresource.zig");
const Common = @import("../class.zig").Common;
const Application = @import("application.zig").Application;
const Surface = @import("surface.zig").Surface;
const Tab = @import("tab.zig").Tab;
const Window = @import("window.zig").Window;

const log = std.log.scoped(.gtk_ghostty_merge_tabs_dialog);

/// Dialog to pick several tabs of a window and merge them into one tab
/// as splits. AdwTabOverview has no multi-selection, so this is separate.
pub const MergeTabsDialog = extern struct {
    const Self = @This();
    parent_instance: Parent,
    pub const Parent = adw.AlertDialog;
    pub const getGObjectType = gobject.ext.defineClass(Self, .{
        .name = "GhosttyMergeTabsDialog",
        .instanceInit = &init,
        .classInit = &Class.init,
        .parent_class = &Class.parent,
        .private = .{ .Type = Private, .offset = &Private.offset },
    });

    const Entry = struct {
        tab: *Tab,
        check: *gtk.CheckButton,
    };

    const Private = struct {
        window: ?*Window,
        /// One entry per tab, in tab order. Owns a reference to each tab.
        entries: []Entry,
        list: *gtk.ListBox,

        pub var offset: c_int = 0;
    };

    fn init(self: *Self, _: *Class) callconv(.c) void {
        gtk.Widget.initTemplate(self.as(gtk.Widget));
        const priv = self.private();
        priv.window = null;
        priv.entries = &.{};
    }

    /// Create the dialog listing every tab of `window`. The window's
    /// selected tab and `preselect` (if any) start checked.
    pub fn new(window: *Window, preselect: ?*Tab) !*Self {
        const self = gobject.ext.newInstance(Self, .{});
        errdefer self.unref();
        const priv = self.private();
        priv.window = window.ref();

        const tab_view = window.getTabView();
        const selected_page = tab_view.getSelectedPage();
        const n: usize = @intCast(tab_view.getNPages());

        const alloc = Application.default().allocator();
        const entries = try alloc.alloc(Entry, n);
        var count: usize = 0;
        errdefer {
            for (entries[0..count]) |entry| entry.tab.unref();
            alloc.free(entries);
        }

        for (0..n) |i| {
            const page = tab_view.getNthPage(@intCast(i));
            const tab = gobject.ext.cast(Tab, page.getChild()) orelse continue;

            const check = gtk.CheckButton.new();
            check.setActive(@intFromBool(page == selected_page or tab == preselect));
            check.as(gtk.Widget).setValign(.center);
            _ = gtk.CheckButton.signals.toggled.connect(
                check,
                *Self,
                checkToggled,
                self,
                .{},
            );

            const row = adw.ActionRow.new();
            row.as(adw.PreferencesRow).setTitle(page.getTitle());
            row.as(adw.PreferencesRow).setUseMarkup(0);
            row.addPrefix(check.as(gtk.Widget));
            row.setActivatableWidget(check.as(gtk.Widget));
            priv.list.append(row.as(gtk.Widget));

            entries[count] = .{ .tab = tab.ref(), .check = check };
            count += 1;
        }

        priv.entries = entries[0..count];
        self.syncResponses();
        return self;
    }

    pub fn present(self: *Self, parent: *gtk.Widget) void {
        self.as(adw.Dialog).present(parent);
    }

    fn checkedCount(self: *Self) usize {
        var count: usize = 0;
        for (self.private().entries) |entry| {
            if (entry.check.getActive() != 0) count += 1;
        }
        return count;
    }

    fn syncResponses(self: *Self) void {
        const enabled: c_int = @intFromBool(self.checkedCount() >= 2);
        const dialog = self.as(adw.AlertDialog);
        dialog.setResponseEnabled("right", enabled);
        dialog.setResponseEnabled("down", enabled);
    }

    fn checkToggled(_: *gtk.CheckButton, self: *Self) callconv(.c) void {
        self.syncResponses();
    }

    fn merge(self: *Self, direction: Surface.Tree.Split.Direction) void {
        const priv = self.private();
        const window = priv.window orelse return;

        // The anchor is the window's current tab if checked, otherwise the
        // first checked tab. The rest follow in tab order.
        const selected_tab: ?*Tab = if (window.getTabView().getSelectedPage()) |page|
            gobject.ext.cast(Tab, page.getChild())
        else
            null;

        const alloc = Application.default().allocator();
        var tabs: std.ArrayList(*Tab) = .empty;
        defer tabs.deinit(alloc);
        var anchor: usize = 0;
        for (priv.entries) |entry| {
            if (entry.check.getActive() == 0) continue;
            if (entry.tab == selected_tab) anchor = tabs.items.len;
            tabs.append(alloc, entry.tab) catch return;
        }
        // Move the anchor to the front, keeping the others in tab order.
        if (anchor > 0) std.mem.rotate(*Tab, tabs.items[0 .. anchor + 1], anchor);

        const merged = window.mergeTabs(tabs.items, direction) catch |err| {
            log.warn("unable to merge tabs err={}", .{err});
            return;
        };
        if (!merged) log.warn("tab selection changed, nothing merged", .{});
    }

    fn response(self: *Self, response_id: [*:0]const u8) callconv(.c) void {
        const id = std.mem.span(response_id);
        if (std.mem.eql(u8, id, "right")) {
            self.merge(.right);
        } else if (std.mem.eql(u8, id, "down")) {
            self.merge(.down);
        }
    }

    fn dispose(self: *Self) callconv(.c) void {
        const priv = self.private();
        if (priv.entries.len > 0) {
            for (priv.entries) |entry| entry.tab.unref();
            Application.default().allocator().free(priv.entries);
            priv.entries = &.{};
        }
        if (priv.window) |window| {
            window.unref();
            priv.window = null;
        }

        gtk.Widget.disposeTemplate(
            self.as(gtk.Widget),
            getGObjectType(),
        );

        gobject.Object.virtual_methods.dispose.call(
            Class.parent,
            self.as(Parent),
        );
    }

    const C = Common(Self, Private);
    pub const as = C.as;
    pub const ref = C.ref;
    pub const unref = C.unref;
    const private = C.private;

    pub const Class = extern struct {
        parent_class: Parent.Class,
        var parent: *Parent.Class = undefined;
        pub const Instance = Self;

        fn init(class: *Class) callconv(.c) void {
            gtk.Widget.Class.setTemplateFromResource(
                class.as(gtk.Widget.Class),
                comptime gresource.blueprint(.{
                    .major = 1,
                    .minor = 5,
                    .name = "merge-tabs-dialog",
                }),
            );

            class.bindTemplateChildPrivate("list", .{});

            gobject.Object.virtual_methods.dispose.implement(class, &dispose);
            adw.AlertDialog.virtual_methods.response.implement(class, &response);
        }

        pub const as = C.Class.as;
        pub const bindTemplateChildPrivate = C.Class.bindTemplateChildPrivate;
    };
};
