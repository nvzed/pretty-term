// Copyright (C) 2026 Shitty team. MIT licensed.
#include "ui_preferences.h"
#include "composer.h"
#include "brand.h"
#include "configuration.h"
#include "options.h"
#include "terminal_colors.h"

#include <std/lib/buffer.h>
#include <std/mem/obj_pool.h>

#define Point MacLegacyPoint
#define Rect MacLegacyRect
#import <AppKit/AppKit.h>
#undef Rect
#undef Point

using namespace stl;

namespace {
    static NSString* string(StringView value) {
        Buffer bytes(value);
        return [NSString stringWithUTF8String:bytes.cStr()] ?: @"";
    }

    static NSString* settingsPath(StringView path) {
        if (path.empty()) {
            return nil;
        }
        return [string(path) stringByAppendingString:@".ui.plist"];
    }

    static NSArray* positions() {
        return @[@"top", @"bottom", @"left", @"right"];
    }

    static NSDictionary* currentValues(const Options& o) {
        auto hex = [](Color c) {
            return [NSString stringWithFormat:@"#%02X%02X%02X", c.red, c.green, c.blue];
        };
        return @{
            @"colorScheme": string(o.colorScheme),
            @"lightScheme": string(o.lightScheme),
            @"darkScheme": string(o.darkScheme),
            @"tabPosition": positions()[(int)o.tabPosition],
            @"fontsize": @((int)o.fontsize).stringValue,
            @"automaticTheme": o.automaticTheme ? @"true" : @"false",
            @"backgroundOpacity": @((int)o.backgroundOpacity).stringValue,
            @"backgroundBlur": o.backgroundBlur ? @"true" : @"false",
            @"statusBar": o.statusBar ? @"true" : @"false",
            @"statusFormat": string(o.statusFormat),
            @"paneBorderColor": o.customPaneBorder ? hex(o.paneBorderColor) : @"",
            @"activePaneColor": o.customActivePane ? hex(o.activePaneColor) : @"",
            @"activePaneWidth": @((int)o.activePaneWidth).stringValue,
        };
    }

    // Only visual settings may override TOML. Never treat a preferences
    // file as a source of shell commands, imports or permission flags.
    static bool valid(NSString* key, NSString* value) {
        if (![value isKindOfClass:NSString.class]) {
            return false;
        }
        if ([key isEqual:@"colorScheme"] || [key isEqual:@"lightScheme"] || [key isEqual:@"darkScheme"]) {
            return TerminalColorScheme::find(StringView(value.UTF8String)) != nullptr;
        }
        if ([key isEqual:@"statusFormat"]) {
            return value.length <= 512;
        }
        if ([key isEqual:@"tabPosition"]) {
            return [positions() containsObject:value];
        }
        if ([key isEqual:@"automaticTheme"] || [key isEqual:@"statusBar"] || [key isEqual:@"backgroundBlur"]) {
            return [value isEqual:@"true"] || [value isEqual:@"false"];
        }
        if ([key isEqual:@"activePaneColor"] || [key isEqual:@"paneBorderColor"]) {
            return [value rangeOfString:@"^#[a-fA-F0-9]{6}$" options:NSRegularExpressionSearch].length == 7 && value.length == 7;
        }
        NSInteger n = value.integerValue;
        if (n < 0 || ![value isEqual:@(n).stringValue]) {
            return false;
        }
        return ([key isEqual:@"fontsize"] && n >= 1 && n <= 255)
            || ([key isEqual:@"backgroundOpacity"] && n <= 100)
            || ([key isEqual:@"activePaneWidth"] && n <= 4);
    }
}

NSString* preferencesChannel(const Composer& composer) {
    NSString* path = settingsPath(composer.opts->configPath);
    if (!path) {
        return nil;
    }
    NSString* absolute = [NSURL fileURLWithPath:path].standardizedURL.path;
    return [NSString stringWithFormat:@"com.pg83.%@.preferences.%llu",
        string(composer.brand->identifier()), (unsigned long long)StringView(absolute.UTF8String).hash64()];
}

void notifyPreferencesChanged(const Composer& composer) {
    // Other processes reload their own file. No settings or paths are
    // taken from the notification.
    [NSDistributedNotificationCenter.defaultCenter postNotificationName:preferencesChannel(composer)
        object:@(NSProcessInfo.processInfo.processIdentifier).stringValue userInfo:nil deliverImmediately:YES];
}

void loadNativePreferences(StringView path, ObjPool& pool, SymbolMap<StringView>& values) {
    @autoreleasepool {
        NSDictionary* saved = [NSDictionary dictionaryWithContentsOfFile:settingsPath(path)];
        for (NSString* key in saved) {
            NSString* value = saved[key];
            if (valid(key, value)) {
                values.insert(pool.intern(StringView(key.UTF8String)), pool.intern(StringView(value.UTF8String)));
            }
        }
    }
}

@interface ThemePreview: NSView {
  @public
    const TerminalColorScheme* scheme;
}
@end

@implementation ThemePreview
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    if (!scheme) {
        [NSColor.controlBackgroundColor setFill];
        NSRectFill(self.bounds);
        [@"No matching themes" drawAtPoint:NSMakePoint(12, 38)
            withAttributes:@{NSForegroundColorAttributeName:NSColor.secondaryLabelColor}];
        return;
    }
    auto rgb = [](const u8* c) {
        return [NSColor colorWithSRGBRed:c[0] / 255.0 green:c[1] / 255.0 blue:c[2] / 255.0 alpha:1];
    };
    [rgb(scheme->background) setFill];
    NSRectFill(self.bounds);
    NSFont* font = [NSFont monospacedSystemFontOfSize:13 weight:NSFontWeightRegular];
    [@"~/project  $ git status" drawAtPoint:NSMakePoint(12, 63)
        withAttributes:@{NSFontAttributeName:font, NSForegroundColorAttributeName:rgb(scheme->foreground)}];
    [@"✓ Working tree clean" drawAtPoint:NSMakePoint(12, 42)
        withAttributes:@{NSFontAttributeName:font, NSForegroundColorAttributeName:rgb(scheme->ansi[2])}];
    for (int i = 0; i < 16; ++i) {
        [rgb(scheme->ansi[i]) setFill];
        NSRectFill(NSMakeRect(12 + i * 18, 12, 17, 18));
    }
}
@end

@interface TerminalSettings: NSWindowController <NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate> {
  @public
    Composer* composer;
    NSMutableDictionary* fields;
    NSDictionary* original;
    NSTextField* feedback;
    NSSearchField* search;
    NSTableView* table;
    NSPopUpButton* role;
    ThemePreview* preview;
    NSArray* catalog;
    NSArray* matches;
    NSMutableDictionary* choices;
}
- (void)populate;
@end

@implementation TerminalSettings
- (void)dealloc {
    [choices release];
    [catalog release];
    [matches release];
    [fields release];
    [original release];
    [super dealloc];
}

- (NSString*)themeKey {
    return @[@"colorScheme", @"lightScheme", @"darkScheme"][role.indexOfSelectedItem];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView*)view {
    (void)view;
    return matches.count;
}

- (id)tableView:(NSTableView*)view objectValueForTableColumn:(NSTableColumn*)column row:(NSInteger)row {
    (void)view;
    (void)column;
    return matches[row];
}

- (void)tableViewSelectionDidChange:(NSNotification*)notification {
    (void)notification;
    [self updatePreview];
}

- (void)updatePreview {
    if (!preview) {
        return;
    }
    NSInteger row = table.selectedRow;
    preview->scheme = row < 0 || (NSUInteger)row >= matches.count ? nullptr
        : TerminalColorScheme::find(StringView([(NSString*)matches[row] UTF8String]));
    preview.needsDisplay = YES;
}

- (void)filter {
    NSString* query = search.stringValue;
    NSArray* themes = catalog[role.indexOfSelectedItem];
    search.placeholderString = [NSString stringWithFormat:@"Search %lu themes", (unsigned long)themes.count];
    NSArray* filtered = query.length ? [themes filteredArrayUsingPredicate:
        [NSPredicate predicateWithFormat:@"SELF CONTAINS[cd] %@", query]] : themes;
    [matches release];
    matches = [filtered copy];
    [table reloadData];
    if (matches.count) {
        NSString* key = [self themeKey];
        NSUInteger index = [matches indexOfObject:choices[key] ?: original[key]];
        if (index == NSNotFound) index = 0;
        [table selectRowIndexes:[NSIndexSet indexSetWithIndex:index] byExtendingSelection:NO];
        [table scrollRowToVisible:index];
    } else {
        [table deselectAll:nil];
    }
    [self updatePreview];
}

- (void)controlTextDidChange:(NSNotification*)notification {
    (void)notification;
    [self filter];
}

- (void)changeRole:(id)sender {
    (void)sender;
    search.stringValue = @"";
    [self filter];
}

- (void)chooseTheme:(id)sender {
    (void)sender;
    if (table.selectedRow < 0 || !preview->scheme) {
        NSBeep();
        return;
    }
    NSString* key = [self themeKey];
    choices[key] = matches[table.selectedRow];
    NSButton* automatic = fields[@"automaticTheme"];
    automatic.state = role.indexOfSelectedItem ? NSControlStateValueOn : NSControlStateValueOff;
    feedback.stringValue = [NSString stringWithFormat:@"%@ • %@ — click Apply to save", role.titleOfSelectedItem, choices[key]];
}

- (void)populate {
    [original release];
    original = [currentValues(*composer->opts) retain];
    for (NSString* key in fields) {
        NSControl* control = fields[key];
        NSString* value = original[key];
        if ([control isKindOfClass:NSPopUpButton.class]) {
            [(NSPopUpButton*)control selectItemWithTitle:value];
        } else if ([control isKindOfClass:NSButton.class]) {
            [(NSButton*)control setState:value.boolValue ? NSControlStateValueOn : NSControlStateValueOff];
        } else {
            control.stringValue = value;
        }
    }
    [choices removeAllObjects];
    [role selectItemAtIndex:composer->opts->automaticTheme ? (composer->darkAppearance ? 2 : 1) : 0];
    [self changeRole:nil];
    feedback.stringValue = @"Command-line options take precedence.";
}

- (void)save:(NSButton*)sender {
    NSString* path = settingsPath(composer->opts->configPath);
    if (!path) {
        feedback.stringValue = @"No configuration path is available.";
        return;
    }
    NSFileManager* files = NSFileManager.defaultManager;
    NSMutableDictionary* saved = [NSMutableDictionary dictionaryWithContentsOfFile:path];
    if (!saved && [files fileExistsAtPath:path]) {
        feedback.stringValue = @"Cannot read the existing preferences file.";
        return;
    }
    if (!saved || sender.tag == 1) {
        saved = [NSMutableDictionary dictionary];
    }
    if (sender.tag != 1) {
        [saved addEntriesFromDictionary:choices];
        for (NSString* key in fields) {
            NSControl* control = fields[key];
            NSString* value;
            if ([control isKindOfClass:NSPopUpButton.class]) {
                value = [(NSPopUpButton*)control titleOfSelectedItem];
            } else if ([control isKindOfClass:NSButton.class]) {
                value = [(NSButton*)control state] == NSControlStateValueOn ? @"true" : @"false";
            } else {
                value = control.stringValue;
            }
            if ([value isEqual:original[key]]) {
                continue;
            }
            if (!value.length && [key hasSuffix:@"Color"]) {
                [saved removeObjectForKey:key];
            } else if (valid(key, value)) {
                saved[key] = value;
            } else {
                feedback.stringValue = [@"Invalid value for " stringByAppendingString:key];
                [self.window makeFirstResponder:control];
                return;
            }
        }
    }
    NSString* directory = path.stringByDeletingLastPathComponent;
    if ((directory.length && ![files createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nullptr])
        || ![saved writeToFile:path atomically:YES]) {
        feedback.stringValue = @"Cannot write preferences. Check file permissions.";
        return;
    }
    const Options* before = composer->opts;
    composer->config->reload();
    if (before == composer->opts) {
        feedback.stringValue = @"Saved, but reload failed. Check your TOML.";
        return;
    }
    notifyPreferencesChanged(*composer);
    [self populate];
    feedback.stringValue = @"Saved. Command-line options take precedence.";
}
@end

void showNativePreferences(Composer& composer) {
    static TerminalSettings* controller = nil;
    if (!controller) {
        NSPanel* panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 855, 490)
            styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:NO];
        panel.title = @"Settings";
        panel.releasedWhenClosed = NO;
        [panel center];
        controller = [[TerminalSettings alloc] initWithWindow:panel];
        [panel release];
        controller->fields = [[NSMutableDictionary alloc] init];
        NSView* content = panel.contentView;
        NSMutableArray* names = [NSMutableArray array];
        NSMutableArray* light = [NSMutableArray array];
        NSMutableArray* dark = [NSMutableArray array];
        auto collect = [&](const TerminalColorScheme* schemes, size_t count) {
            for (size_t i = 0; i < count; ++i) {
                NSString* name = [NSString stringWithUTF8String:schemes[i].name];
                [names addObject:name];
                const bool hasLight = [name rangeOfString:@"light" options:NSCaseInsensitiveSearch].location != NSNotFound;
                const bool hasDark = [name rangeOfString:@"dark" options:NSCaseInsensitiveSearch].location != NSNotFound;
                // Use background brightness when the name gives no clear hint.
                const u8* bg = schemes[i].background;
                const bool isLight = hasLight != hasDark ? hasLight
                    : 299 * bg[0] + 587 * bg[1] + 114 * bg[2] >= 128000;
                [(isLight ? light : dark) addObject:name];
            }
        };
        collect(TerminalColorScheme::builtins(), TerminalColorScheme::builtinCount());
        collect(TerminalColorScheme::all(), TerminalColorScheme::count());
        controller->catalog = [@[names, light, dark] retain];
        controller->choices = [[NSMutableDictionary alloc] init];
        NSPopUpButton* role = [[[NSPopUpButton alloc] initWithFrame:NSMakeRect(508, 438, 324, 26) pullsDown:NO] autorelease];
        [role addItemsWithTitles:@[@"Fixed theme", @"Light theme", @"Dark theme"]];
        role.target = controller;
        role.action = @selector(changeRole:);
        role.identifier = @"themeRole";
        [content addSubview:role];
        controller->role = role;
        NSSearchField* search = [[[NSSearchField alloc] initWithFrame:NSMakeRect(510, 403, 320, 26)] autorelease];
        search.placeholderString = [NSString stringWithFormat:@"Search %lu themes", (unsigned long)names.count];
        search.delegate = controller;
        [content addSubview:search];
        controller->search = search;
        NSScrollView* scroll = [[[NSScrollView alloc] initWithFrame:NSMakeRect(510, 165, 320, 228)] autorelease];
        scroll.hasVerticalScroller = YES;
        scroll.borderType = NSBezelBorder;
        NSTableView* table = [[[NSTableView alloc] initWithFrame:scroll.contentView.bounds] autorelease];
        NSTableColumn* column = [[[NSTableColumn alloc] initWithIdentifier:@"Theme"] autorelease];
        column.width = 297;
        [table addTableColumn:column];
        table.headerView = nil;
        table.rowHeight = 23;
        table.dataSource = controller;
        table.delegate = controller;
        table.target = controller;
        table.action = @selector(chooseTheme:);
        table.doubleAction = @selector(chooseTheme:);
        [table setAccessibilityLabel:@"Themes"];
        scroll.documentView = table;
        [content addSubview:scroll];
        controller->table = table;
        controller->preview = [[[ThemePreview alloc] initWithFrame:NSMakeRect(510, 63, 320, 92)] autorelease];
        [content addSubview:controller->preview];
        NSButton* choose = [NSButton buttonWithTitle:@"Use Selected Theme" target:controller action:@selector(chooseTheme:)];
        choose.frame = NSMakeRect(507, 14, 326, 32);
        [content addSubview:choose];
        CGFloat y = 438;
        auto row = [&](NSString* key, NSString* title, NSControl* control) {
            NSTextField* label = [NSTextField labelWithString:title];
            label.frame = NSMakeRect(24, y + 3, 200, 21);
            [content addSubview:label];
            control.frame = NSMakeRect(226, y, 258, 26);
            control.identifier = key;
            [control setAccessibilityLabel:title];
            [content addSubview:control];
            controller->fields[key] = control;
            y -= 36;
        };
        auto text = []() { return [NSTextField textFieldWithString:@""]; };
        auto check = [](NSString* title) { return [NSButton checkboxWithTitle:title target:nil action:nil]; };
        NSPopUpButton* position = [[[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
        [position addItemsWithTitles:positions()];
        row(@"tabPosition", @"Tab position", position);
        row(@"fontsize", @"Font size (1–255 pt)", text());
        row(@"automaticTheme", @"Appearance", check(@"Follow system theme"));
        row(@"backgroundOpacity", @"Background opacity (0–100)", text());
        row(@"backgroundBlur", @"Background material", check(@"Blur behind translucent cells"));
        row(@"paneBorderColor", @"Idle divider (#RRGGBB)", text());
        row(@"activePaneColor", @"Focused pane (#RRGGBB)", text());
        row(@"activePaneWidth", @"Focus outline (0–4 pt)", text());
        row(@"statusBar", @"Status bar", check(@"Show below terminal"));
        row(@"statusFormat", @"Status format", text());
        NSTextField* hint = [NSTextField labelWithString:@"Status fields   {tab}   {panes}   {grid}   {font}   {title}"];
        hint.frame = NSMakeRect(24, 85, 460, 20);
        [content addSubview:hint];
        controller->feedback = [NSTextField labelWithString:@""];
        controller->feedback.frame = NSMakeRect(24, 60, 460, 20);
        controller->feedback.textColor = NSColor.secondaryLabelColor;
        [content addSubview:controller->feedback];
        for (int i = 0; i < 2; ++i) {
            NSButton* button = [NSButton buttonWithTitle:i ? @"Reset to Config" : @"Apply" target:controller action:@selector(save:)];
            button.tag = i;
            button.frame = NSMakeRect(i ? 16 : 374, 14, i ? 150 : 116, 32);
            if (!i) {
                button.keyEquivalent = @"\r";
            }
            [content addSubview:button];
        }
    }
    controller->composer = &composer;
    if (!controller.window.visible) {
        [controller populate];
    }
    [controller showWindow:nil];
    [controller.window makeKeyAndOrderFront:nil];
}
