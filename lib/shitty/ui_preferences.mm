// Copyright (C) 2026 Shitty team. MIT licensed.
#include "ui_preferences.h"
#include "composer.h"
#include "configuration.h"
#include "options.h"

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

@interface TerminalSettings: NSWindowController {
  @public
    Composer* composer;
    NSMutableDictionary* fields;
    NSDictionary* original;
    NSTextField* feedback;
}
- (void)populate;
@end

@implementation TerminalSettings
- (void)dealloc {
    [fields release];
    [original release];
    [super dealloc];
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
    [self populate];
    feedback.stringValue = @"Saved. Command-line options take precedence.";
}
@end

void showNativePreferences(Composer& composer) {
    static TerminalSettings* controller = nil;
    if (!controller) {
        NSPanel* panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 510, 490)
            styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:NO];
        panel.title = @"Settings";
        panel.releasedWhenClosed = NO;
        [panel center];
        controller = [[TerminalSettings alloc] initWithWindow:panel];
        [panel release];
        controller->fields = [[NSMutableDictionary alloc] init];
        NSView* content = panel.contentView;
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
