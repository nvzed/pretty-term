/*
 * Copyright (C) 2026 Shitty team
 * MIT licensed
 * See the file LICENSE.MIT for the full license.
 */

#include <lib/shitty/options.h>
#include <lib/shitty/terminal_colors.h>
#include <lib/shitty/configuration.h>
#include <lib/shitty/session.h>
#include <lib/vterm/listener.h>
#include <lib/shitty/composer.h>
#include <lib/shitty/ui_csd_tabs.h>
#include <lib/shitty/ui_preferences.h>

#include <std/lib/buffer.h>
#include <std/mem/obj_pool.h>

#include <plt/window.h>
#include <plt/platform_cocoa.h>
#include <plt/platform.h>

#define Point MacLegacyPoint
#define Rect MacLegacyRect
#import <AppKit/AppKit.h>
#undef Rect
#undef Point

#import <objc/runtime.h>

#include <assert.h>
#include <stdio.h>

using namespace stl;

namespace {
    struct TestSessions final: SessionSet {
        Vterm* activeTerminal() const override {
            return nullptr;
        }

        size_t panes = 0;
        size_t focus = 0;
        size_t visiblePaneCount() const override {
            return panes;
        }

        bool visiblePane(size_t index, VisiblePane& pane) const override {
            pane.cellX = index * 11;
            pane.columns = 10;
            pane.rows = 5;
            pane.focused = index == focus;
            return index < panes;
        }

        size_t count() const override {
            return tabCount;
        }

        u64 firstId = 1;
        u64 tabId(size_t index) const override {
            return index < tabCount ? firstId + index : 0;
        }

        size_t activeIndex() const override {
            return active;
        }

        StringView title(size_t index) const override {
            return index == 0 ? StringView(u8"First title") : StringView(u8"Second title");
        }

        TabDecoration labels[100]{};
        TabDecoration decoration(size_t index) const override {
            return labels[index];
        }
        void decorate(size_t index, TabDecoration value) override {
            labels[index] = value;
        }

        void activate(size_t index) override {
            active = index;
        }

        bool renameTab(size_t index, StringView title) override {
            renamed = index;
            name = Buffer(title);
            return true;
        }

        void newSession() override {
        }

        bool closed = false;
        bool close(size_t) override {
            closed = true;
            return true;
        }

        bool prepareContextMenu(int, int, int&) override {
            return false;
        }

        bool splitVertical() override {
            return false;
        }

        bool splitHorizontal() override {
            return false;
        }

        bool closeFocusedPane() override {
            return false;
        }

        bool focusNextPane() override {
            return false;
        }

        bool focusPreviousPane() override {
            return false;
        }

        bool focusPane(PaneDirection) override {
            return false;
        }

        size_t tabCount = 2;
        size_t active = 0;
        size_t renamed = (size_t)(-1);
        Buffer name;
    };

    static NSView* findView(NSView* parent, Class type) {
        if ([parent isKindOfClass:type]) {
            return parent;
        }
        for (NSView* child in parent.subviews) {
            if (NSView* match = findView(child, type)) {
                return match;
            }
        }
        return nil;
    }

    static void drainMainQueue() {
        __block BOOL done = NO;
        dispatch_async(dispatch_get_main_queue(), ^{
          done = YES;
        });
        NSDate* const deadline = [NSDate dateWithTimeIntervalSinceNow:2];
        while (!done && deadline.timeIntervalSinceNow > 0) {
            [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.001]];
        }
        assert(done);
    }

    static void publishTabs(Composer& composer) {
        for (IntrusiveNode* node = composer.sessionsChangedListeners.mutFront(); node != composer.sessionsChangedListeners.mutEnd(); node = node->next) {
            static_cast<Listener*>(node)->onListen();
        }
        drainMainQueue();
    }

    static NSMenu* capturedMenu = nil;

    static void captureContextMenu(id, SEL, NSMenu* menu, NSEvent*, NSView*) {
        capturedMenu = [menu retain];
    }

    static NSMenuItem* renameItem(NSMenu* menu) {
        NSMenuItem* const item = [menu itemWithTitle:@"Rename Tab\u2026"];
        assert(item != nil);
        return item;
    }

    static void activate(NSMenuItem* item) {
        assert([NSApp sendAction:item.action to:item.target from:item]);
        drainMainQueue();
    }

    static NSTextView* fieldEditor(NSWindow* window, const char* stage) {
        NSResponder* const responder = window.firstResponder;
        if (![responder isKindOfClass:[NSTextView class]]) {
            fprintf(stderr, "%s: expected the tab field editor, got %s (content %s, layout %s)\n", stage, NSStringFromClass(responder.class).UTF8String, NSStringFromRect(window.contentView.bounds).UTF8String, NSStringFromRect(window.contentLayoutRect).UTF8String);
            abort();
        }
        NSTextView* const editor = (NSTextView*)(responder);
        assert(editor.isFieldEditor);
        return editor;
    }
}

int main() {
    @autoreleasepool {
        ObjPool::Ref pool = ObjPool::fromMemory();
        Composer& composer = *pool->make<Composer>(pool.mutPtr());
        Options* const options = pool->make<Options>();
        NSArray* arguments = NSProcessInfo.processInfo.arguments;
        if (arguments.count == 3 && [arguments[1] isEqual:@"--publish-theme"]) {
            NSString* path = arguments[2];
            options->configPath = pool->intern(StringView(path.UTF8String));
            composer.setOptions(options);
            assert([@{@"colorScheme": @"3024 Night"} writeToFile:[path stringByAppendingString:@".ui.plist"] atomically:YES]);
            notifyPreferencesChanged(composer);
            return 0;
        }
        [NSApplication sharedApplication];
        NSApp.mainMenu = plt::cocoaBuildMainMenu(@"Pretty");
        NSString* configPath = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        options->configPath = pool->intern(StringView(configPath.UTF8String));
        options->tabPosition = TabPosition::Left;
        composer.setOptions(options);
        TestSessions sessions;
        composer.sessions = &sessions;
        composer.platform = plt::Platform::create(*pool);
        composer.window = composer.platform->createWindow(*pool, {.width = 640, .height = 400});
        NSWindow* const window = (__bridge NSWindow*)(composer.window->renderContext().window);
        NSView* const content = window.contentView;
        [window makeKeyWindow];
        assert([window makeFirstResponder:content]);
        createCsdTabsUi(*pool, composer);
        publishTabs(composer);
        NSArray* titles = @[@"File", @"Edit", @"View", @"Tab", @"Pane", @"Window"];
        for (NSUInteger i = 0; i < titles.count; ++i) {
            assert([[NSApp.mainMenu itemAtIndex:i + 1].title isEqual:titles[i]]);
        }
        NSMenu* tabMenu = [NSApp.mainMenu itemWithTitle:@"Tab"].submenu;
        assert(![tabMenu itemWithTitle:@"Settings…"] && ![tabMenu itemWithTitle:@"Split Down"]);
        assert([[NSApp.mainMenu itemWithTitle:@"Pane"].submenu itemWithTitle:@"Split Down"]);
        assert([[NSApp.mainMenu itemWithTitle:@"File"].submenu itemWithTitle:@"New Tab"]);
        assert(composer.tabStripThickness > 0);
        NSView* const strip = content.subviews.lastObject;
        assert(strip != nil);

        // Capture the real right-click menu without a modal tracking loop.
        Method const popup = class_getClassMethod(NSMenu.class, @selector(popUpContextMenu:withEvent:forView:));
        IMP const original = method_setImplementation(popup, (IMP)(captureContextMenu));
        const NSPoint point = [strip convertPoint:NSMakePoint(40, 42) toView:nil];
        NSEvent* const click = [NSEvent mouseEventWithType:NSEventTypeRightMouseDown location:point modifierFlags:0 timestamp:0 windowNumber:window.windowNumber context:nil eventNumber:1 clickCount:1 pressure:1];
        [strip rightMouseDown:click];
        method_setImplementation(popup, original);
        assert(capturedMenu != nil);
        activate([[capturedMenu itemWithTitle:@"Tab Icon"].submenu itemAtIndex:2]);
        NSMenuItem* green = [[capturedMenu itemWithTitle:@"Color Label"].submenu itemAtIndex:4];
        assert([green.attributedTitle.string hasPrefix:@"●  Green"]);
        assert([green.attributedTitle attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:nullptr] != nil);
        activate(green);
        NSMenu* agentMenu = [[capturedMenu itemWithTitle:@"Tab Icon"].submenu itemWithTitle:@"AI Agents"].submenu;
        assert(agentMenu.numberOfItems == 9);
        assert([[agentMenu itemAtIndex:0].title containsString:@"Codex"]);
        activate([agentMenu itemWithTitle:@"Codex"]);
        assert(sessions.labels[1].icon == 9 && sessions.labels[1].color == 4);
        NSMenu* moreAgents = [agentMenu itemWithTitle:@"More Agents"].submenu;
        assert(moreAgents.numberOfItems == 8);
        for (NSMenu* group in @[agentMenu, moreAgents]) {
            for (NSMenuItem* item in group.itemArray) {
                assert(item.submenu || item.image.isValid);
            }
        }
        activate([agentMenu itemWithTitle:@"Pi"]);
        assert(sessions.labels[1].icon == 12);
        assert(sessions.labels[0].icon == 0);
        publishTabs(composer);

        NSMenuItem* const appRename = renameItem([NSApp.mainMenu itemWithTitle:@"Tab"].submenu);
        activate(appRename);
        NSTextView* editor = fieldEditor(window, "app menu after opening a context menu");
        assert([editor.string isEqualToString:@"First title"]);
        assert(NSEqualRanges(editor.selectedRange, NSMakeRange(0, editor.string.length)));
        [editor insertText:@"Discarded" replacementRange:NSMakeRange(NSNotFound, 0)];
        [editor doCommandBySelector:@selector(cancelOperation:)];
        assert(window.firstResponder == content);
        assert(strip.subviews.count == 0);
        assert(sessions.renamed == (size_t)(-1));

        activate(renameItem(capturedMenu));
        editor = fieldEditor(window, "context menu");
        assert(sessions.active == 1);
        assert([editor.string isEqualToString:@"Second title"]);

        // An earlier shell exits while the rename editor is open.
        sessions.firstId = 2;
        sessions.active = 0;
        publishTabs(composer);
        [editor doCommandBySelector:@selector(insertNewline:)];
        assert(sessions.renamed == 0);
        sessions.renamed = (size_t)(-1);
        sessions.firstId = 1;
        publishTabs(composer);
        activate(renameItem(capturedMenu));
        editor = fieldEditor(window, "before removing strip");

        // Removing the strip cancels its editor. The app command can
        // then open and commit a new editor for the only remaining tab.
        sessions.active = 0;
        sessions.tabCount = 1;
        publishTabs(composer);
        assert(composer.tabStripThickness == 0);
        assert(window.firstResponder == content);
        assert(sessions.renamed == (size_t)(-1));
        activate(appRename);
        editor = fieldEditor(window, "single-tab app menu");
        assert([editor.string isEqualToString:@"First title"]);
        assert(NSEqualRanges(editor.selectedRange, NSMakeRange(0, editor.string.length)));
        [editor insertText:@"Renamed" replacementRange:NSMakeRange(NSNotFound, 0)];
        [editor doCommandBySelector:@selector(insertNewline:)];
        assert(sessions.renamed == 0);
        assert(StringView(sessions.name) == StringView(u8"Renamed"));
        assert(window.firstResponder == content);
        assert(content.subviews.count == 1);
        NSView* observer = content.subviews.firstObject;
        assert([observer isKindOfClass:NSClassFromString(@"TerminalAppearanceObserver")]);
        observer.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        assert(composer.darkAppearance);
        observer.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
        assert(!composer.darkAppearance);

        options->backgroundOpacity = 75;
        options->backgroundBlur = true;
        publishTabs(composer);
        assert(window.backgroundColor.alphaComponent == 0);
        auto* siblings = content.superview.subviews;
        NSUInteger index = [siblings indexOfObject:content];
        assert(index > 0 && [siblings[index - 1] isKindOfClass:NSVisualEffectView.class]);
        auto titleBacking = [&]() -> NSView* {
            for (NSView* child in content.superview.subviews) {
                if ([child isKindOfClass:NSClassFromString(@"TerminalTitleBackground")]) {
                    return child;
                }
            }
            return nil;
        };
        auto checkTitleBounds = [&]() {
            NSView* background = titleBacking();
            assert(background);
            NSRect paint = [background convertRect:background.bounds toView:nil];
            NSRect terminal = [content convertRect:content.bounds toView:nil];
            NSArray* layers = content.superview.subviews;
            assert([layers indexOfObject:background] < [layers indexOfObject:content]);
            assert(background.wantsLayer && background.layer.masksToBounds);
            assert(NSHeight(paint) > 0 && NSHeight(paint) < 100);
            assert(NSMinY(paint) == NSMaxY(terminal));
            assert(!NSIntersectsRect(paint, terminal));
        };
        checkTitleBounds();
        [window setContentSize:NSMakeSize(1820, 1424)];
        drainMainQueue();
        checkTitleBounds();
        sessions.tabCount = 2;
        const bool direct = [window standardWindowButton:NSWindowZoomButton].superview == content.superview;
        auto checkCaption = [&](bool topTabs) {
            NSView* frame = content.superview;
            NSTextField* caption = (NSTextField*)findView(frame, NSClassFromString(@"TerminalWindowTitle"));
            assert((window.titleVisibility == NSWindowTitleHidden) == (direct || topTabs));
            if (!direct || topTabs) {
                assert(!caption);
                return;
            }
            assert(caption && [caption.stringValue isEqualToString:window.title]);
            assert(NSWidth(caption.frame) > 0 && NSHeight(caption.frame) > 0);
            assert(!NSIntersectsRect(caption.frame, content.frame));
            assert(NSMinX(caption.frame) > NSMaxX([window standardWindowButton:NSWindowZoomButton].frame));
            assert([caption hitTest:NSZeroPoint] == nil);
        };
        window.title = @"Pretty";
        TabPosition edges[] = {TabPosition::Top, TabPosition::Bottom, TabPosition::Right,
                               TabPosition::Left, TabPosition::Top, TabPosition::Bottom};
        for (auto edge : edges) {
            options->tabPosition = edge;
            options->statusBar = edge == TabPosition::Bottom;
            options->statusFormat = StringView(u8"{tab} {title}");
            publishTabs(composer);
            NSView* backing = titleBacking();
            assert(backing && backing.isOpaque && !backing.hidden);
            checkTitleBounds();
            assert(NSWidth(backing.frame) >= NSWidth(content.bounds));
            assert([backing hitTest:NSZeroPoint] == nil && backing.mouseDownCanMoveWindow);
            NSBitmapImageRep* pixels = [backing bitmapImageRepForCachingDisplayInRect:backing.bounds];
            [backing cacheDisplayInRect:backing.bounds toBitmapImageRep:pixels];
            assert(pixels.pixelsWide > 0 && pixels.pixelsHigh > 0);
            assert([pixels colorAtX:pixels.pixelsWide / 2 y:pixels.pixelsHigh / 2].alphaComponent == 1);
            assert(window.backgroundColor.alphaComponent == 0);
            checkCaption(edge == TabPosition::Top);
        }
        // A crowded strip must still select a tab, even when the
        // entire cell is narrower than the usual close button.
        sessions.tabCount = 100;
        const TabPosition crowdedEdges[] = {TabPosition::Top, TabPosition::Bottom};
        for (auto edge : crowdedEdges) {
            options->tabPosition = edge;
            publishTabs(composer);
            NSView* tabs = findView(content.superview, NSClassFromString(edge == TabPosition::Top ? @"CsdTabBarView" : @"TabStripView"));
            assert(tabs);
            if (edge == TabPosition::Top) {
                NSRect stripRect = [tabs convertRect:tabs.bounds toView:nil];
                assert(NSHeight(stripRect) > 0);
                assert(!NSIntersectsRect(stripRect, [content convertRect:content.bounds toView:nil]));
            }
            sessions.active = 1;
            NSPoint pos = [tabs convertPoint:NSMakePoint(5, NSMidY(tabs.bounds)) toView:nil];
            [tabs mouseDown:[NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:pos modifierFlags:0 timestamp:0 windowNumber:window.windowNumber context:nil eventNumber:2 clickCount:1 pressure:1]];
            assert(!sessions.closed && sessions.active == 0);
        }
        sessions.tabCount = 1;
        options->statusBar = false;
        options->backgroundBlur = false;
        publishTabs(composer);
        assert(titleBacking().isOpaque);
        options->backgroundOpacity = 100;
        publishTabs(composer);
        assert(window.backgroundColor.alphaComponent == 1);
        assert(titleBacking() == nil);
        window.title = @"zsh";
        publishTabs(composer);
        checkCaption(false);
        [window setContentSize:NSMakeSize(420, 280)];
        window.title = [@"long shell title " stringByPaddingToLength:250 withString:@"x" startingAtIndex:0];
        publishTabs(composer);
        checkCaption(false);

        sessions.panes = 2;
        options->activePaneWidth = 2;
        composer.geometry.cellPixelWidth = 8;
        composer.geometry.cellPixelHeight = 16;
        publishTabs(composer);
        NSView* outline = content.subviews.lastObject;
        assert([outline isKindOfClass:NSClassFromString(@"PaneOutline")]);
        assert([outline hitTest:NSZeroPoint] == nil);
        CGFloat x = outline.frame.origin.x;
        sessions.focus = 1;
        publishTabs(composer);
        assert(outline.frame.origin.x > x);
        sessions.panes = 1;
        publishTabs(composer);
        assert(content.subviews.count == 1);

        options->statusBar = true;
        options->statusFormat = StringView(u8"{tab} · {panes} panes · {title} — 日本語");
        sessions.tabCount = 2;
        options->tabPosition = TabPosition::Bottom;
        publishTabs(composer);
        assert(composer.statusThickness && composer.tabStripThickness);
        NSTextField* status = nil;
        for (NSView* view in content.subviews) {
            if ([view isKindOfClass:NSTextField.class]) {
                status = (NSTextField*)view;
            }
        }
        assert([status.stringValue isEqual:@"  1/2 · 1 pane · First title — 日本語"]);
        sessions.panes = 2;
        publishTabs(composer);
        assert([status.stringValue isEqual:@"  1/2 · 2 panes · First title — 日本語"]);
        sessions.panes = 1;
        assert(status.frame.origin.y == composer.tabStripThickness || content.isFlipped);
        options->statusBar = false;
        publishTabs(composer);
        assert(composer.statusThickness == 0);

        NSString* source = @"# preserve this comment\nbackgroundOpacity = 81\nbg = '#112233'\nfg = '#abcdef'\ncolor1 = '#102030'\n";
        assert([source writeToFile:configPath atomically:YES encoding:NSUTF8StringEncoding error:nullptr]);
        composer.config = Config::create(composer);
        char program[] = "pt";
        char flag[] = "-config";
        char* args[] = {program, flag, (char*)configPath.UTF8String, nullptr};
        int argc = 3;
        composer.config->initialize(&argc, args);
        assert(composer.opts->backgroundOpacity == 81);
        NSMenu* app = NSApp.mainMenu.itemArray.firstObject.submenu;
        assert([app itemWithTitle:@"Open Configuration File…"]);
        assert([[app itemWithTitle:@"Settings…"].keyEquivalent isEqual:@","]);
        activate([app itemWithTitle:@"Settings…"]);
        NSWindow* panel = nil;
        for (NSWindow* current in NSApp.windows) {
            if ([current.title isEqual:@"Settings"]) {
                panel = current;
            }
        }
        assert(panel.visible);
        NSTextField* opacity = nil;
        NSButton* apply = nil;
        NSButton* reset = nil;
        NSSearchField* search = nil;
        NSTableView* table = nil;
        NSButton* choose = nil;
        NSPopUpButton* role = nil;
        for (NSView* view in panel.contentView.subviews) {
            if ([view isKindOfClass:NSSearchField.class]) search = (NSSearchField*)view;
            if ([view isKindOfClass:NSScrollView.class]) table = (NSTableView*)[(NSScrollView*)view documentView];
            if ([view.identifier isEqual:@"themeRole"]) role = (NSPopUpButton*)view;
            if ([view.identifier isEqual:@"backgroundOpacity"]) {
                opacity = (NSTextField*)view;
            }
            if ([view isKindOfClass:NSButton.class]) {
                NSButton* button = (NSButton*)view;
                if ([button.title isEqual:@"Use Selected Theme"]) choose = button;
                if ([button.title isEqual:@"Apply"]) apply = button;
                if ([button.title isEqual:@"Reset to Config"]) reset = button;
            }
        }
        assert(apply && reset && opacity.integerValue == 81);
        opacity.stringValue = @"101";
        [apply performClick:nil];
        assert(composer.opts->backgroundOpacity == 81);
        opacity.stringValue = @"55";
        [apply performClick:nil];
        drainMainQueue();
        assert(composer.opts->backgroundOpacity == 55);
        composer.config->reload();
        assert(composer.opts->backgroundOpacity == 55);
        assert(search && choose && role && table.numberOfRows > 1700);
        auto filter = [&](NSString* query) {
            search.stringValue = query;
            [search.delegate controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification object:search]];
        };
        filter(@"no-such-theme-7613");
        assert(table.numberOfRows == 0);
        filter(@"builtin tango light");
        assert(table.numberOfRows == 1);
        assert(table.action && [table sendAction:table.action to:table.target]);
        [apply performClick:nil];
        drainMainQueue();
        assert(composer.opts->colorScheme == StringView(u8"Builtin Tango Light"));
        assert(composer.opts->vt.bg == TerminalColorScheme::find(composer.opts->colorScheme)->backgroundColor());
        const auto* selected = TerminalColorScheme::find(composer.opts->colorScheme);
        assert(composer.opts->vt.fg == selected->foregroundColor());
        assert(composer.opts->vt.palette[1] == selected->ansiPalette()[1]);
        [role selectItemAtIndex:2];
        [role sendAction:role.action to:role.target];
        filter(@"classic");
        [choose performClick:nil];
        [apply performClick:nil];
        drainMainQueue();
        assert(composer.opts->automaticTheme);
        assert(composer.opts->darkScheme == StringView(u8"classic"));
        observer.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        drainMainQueue();
        assert(composer.opts->vt.bg == TerminalColorScheme::find(StringView(u8"classic"))->backgroundColor());
        [reset performClick:nil];
        drainMainQueue();
        assert(composer.opts->backgroundOpacity == 81);
        assert(!composer.opts->automaticTheme);
        assert(composer.opts->vt.bg.red == 0x11 && composer.opts->vt.palette[1].blue == 0x30);
        assert([[NSString stringWithContentsOfFile:configPath encoding:NSUTF8StringEncoding error:nullptr] isEqual:source]);
        [panel makeKeyAndOrderFront:nil];
        drainMainQueue();
        activate([[NSApp.mainMenu itemWithTitle:@"File"].submenu itemWithTitle:@"Close"]);
        NSDate* deadline = [NSDate dateWithTimeIntervalSinceNow:1];
        while (panel.visible && deadline.timeIntervalSinceNow > 0) {
            [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        }
        if (panel.visible) {
            NSLog(@"Close failed, key %@, ordered %@", NSApp.keyWindow, NSApp.orderedWindows);
        }
        assert(!panel.visible);
        NSTask* peer = [[[NSTask alloc] init] autorelease];
        peer.executableURL = NSBundle.mainBundle.executableURL;
        peer.arguments = @[@"--publish-theme", configPath];
        assert([peer launchAndReturnError:nullptr]);
        [peer waitUntilExit];
        assert(peer.terminationStatus == 0);
        deadline = [NSDate dateWithTimeIntervalSinceNow:3];
        while (composer.opts->colorScheme != StringView(u8"3024 Night") && deadline.timeIntervalSinceNow > 0) {
            [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        }
        assert(composer.opts->colorScheme == StringView(u8"3024 Night"));
        assert(composer.opts->vt.bg == TerminalColorScheme::find(composer.opts->colorScheme)->backgroundColor());
        [NSFileManager.defaultManager removeItemAtPath:configPath error:nullptr];
        [NSFileManager.defaultManager removeItemAtPath:[configPath stringByAppendingString:@".ui.plist"] error:nullptr];

        [capturedMenu release];
        NSApp.mainMenu = nil;
        puts("Cocoa tab rename regressions passed");
    }
}
