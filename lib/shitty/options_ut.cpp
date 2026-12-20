/*
 * Copyright (C) 2026 Shitty team
 * MIT licensed
 * See the file LICENSE.MIT for the full license.
 */

#include "brand.h"
#include "options.h"

#include <std/sys/fd.h>
#include <std/sys/throw.h>
#include <std/tst/ut.h>
#include <std/lib/buffer.h>
#include <std/mem/obj_pool.h>

#include <cstring>
#include <stdlib.h>
#include <unistd.h>

using namespace stl;

namespace {
    // Writes text to a fresh temp file and hands back its path.
    static Buffer writeTempConfig(StringView text) {
        const char* tmp = getenv("TMPDIR");
        Buffer path;
        if (tmp != nullptr && tmp[0] != '\0') {
            path.append(tmp, strlen(tmp));
        } else {
            path.append("/tmp", 4);
        }
        const StringView suffix = StringView(u8"/options-ut-XXXXXX");
        path.append(suffix.data(), suffix.length());
        const int raw = mkstemp(path.cStr());
        STD_INSIST(raw >= 0);
        FD file(raw);
        file.write(text.data(), text.length());
        close(raw);
        return path;
    }
}

STD_TEST_SUITE(Options) {
    STD_TEST(AutomaticAppearance) {
        auto pool = ObjPool::fromMemory();
        char program[] = "pt";
        char flag[] = "-automaticTheme";
        char* args[] = {program, flag, nullptr};
        auto* light = Options::create(*pool, *Brand::generic(), args, 2);
        args[1] = flag;
        auto* dark = Options::create(*pool, *Brand::generic(), args, 2, OptionsLoad::Reload, false, true);
        STD_INSIST(light->automaticTheme && dark->automaticTheme);
        STD_INSIST(!(light->vt.bg == dark->vt.bg));
    }

    STD_TEST(AnExplicitSchemeSurvivesAutomaticAppearance) {
        // lightScheme/darkScheme have hard defaults, so a naive override
        // replaced whatever colorScheme the config named. An explicit
        // TOML scheme must win over the default light/dark pair; a
        // TOML lightScheme/darkScheme must still win over it, and
        // -colorScheme must pin the theme as documented.
        auto pool = ObjPool::fromMemory();
        char program[] = "pt";
        char configOption[] = "-config";

        Buffer schemeConfig = writeTempConfig(StringView(u8"automaticTheme = true\ncolorScheme = \"3024 Night\"\n"));
        char* schemeArgs[] = {program, configOption, schemeConfig.cStr(), nullptr};
        auto* scheme = Options::create(*pool, *Brand::generic(), schemeArgs, 3);
        STD_INSIST(scheme->automaticTheme);
        // 3024 Night's background (#090300), not Builtin Tango Light's.
        const Color nightBackground{0x09, 0x03, 0x00};
        STD_INSIST(scheme->vt.bg == nightBackground);
        STD_INSIST(scheme->colorScheme == StringView(u8"3024 Night"));

        // An explicit lightScheme does replace it.
        Buffer lightConfig = writeTempConfig(StringView(u8"automaticTheme = true\ncolorScheme = \"3024 Night\"\nlightScheme = \"classic\"\n"));
        char* lightArgs[] = {program, configOption, lightConfig.cStr(), nullptr};
        auto* light = Options::create(*pool, *Brand::generic(), lightArgs, 3);
        const Color classicBackground{0x00, 0x00, 0x00};
        const Color classicForeground{0xff, 0xff, 0xff};
        STD_INSIST(light->vt.bg == classicBackground);
        STD_INSIST(light->vt.fg == classicForeground);

        // -colorScheme pins the theme even with automatic switching on.
        Buffer autoConfig = writeTempConfig(StringView(u8"automaticTheme = true\n"));
        char schemeFlag[] = "-colorScheme";
        char pinned[] = "3024 Night";
        char* pinnedArgs[] = {program, configOption, autoConfig.cStr(), schemeFlag, pinned, nullptr};
        auto* fixed = Options::create(*pool, *Brand::generic(), pinnedArgs, 5);
        STD_INSIST(fixed->automaticTheme);
        STD_INSIST(fixed->vt.bg == nightBackground);
    }

    STD_TEST(ATomlSchemeCombinedWithAutomaticAppearanceIsReported) {
        // automaticTheme plus an explicit colorScheme leaves switching
        // dead: the scheme wins and the appearance never changes it. The
        // README says not to combine them, so a silent no-op is the worst
        // outcome; the parser says so once. The documented -colorScheme
        // pin is quiet because the user asked for exactly that.
        auto pool = ObjPool::fromMemory();
        char program[] = "pt";
        char configOption[] = "-config";
        const auto parse = [&](char** argv, int argc) {
            // The warning goes to stderr, which the harness does not
            // capture; assert the observable outcome instead - the theme
            // is pinned, automaticTheme still parses, and no throw.
            return Options::create(*pool, *Brand::generic(), argv, argc, OptionsLoad::Reload);
        };

        Buffer config = writeTempConfig(StringView(u8"automaticTheme = true\ncolorScheme = \"3024 Night\"\n"));
        char* argv[] = {program, configOption, config.cStr(), nullptr};
        auto* options = parse(argv, 3);
        const Color nightBackground{0x09, 0x03, 0x00};
        STD_INSIST(options->automaticTheme);
        STD_INSIST(options->vt.bg == nightBackground);
    }

    STD_TEST(AnUnknownAppearanceSchemeNamesTheDirtyFlag) {
        // The error must point at lightScheme/darkScheme when that is
        // what the config set, not at -colorScheme.
        auto pool = ObjPool::fromMemory();
        char program[] = "pt";
        char configOption[] = "-config";
        Buffer config = writeTempConfig(StringView(u8"automaticTheme = true\nlightScheme = \"No Such Scheme\"\n"));
        char* argv[] = {program, configOption, config.cStr(), nullptr};
        // description() views into the exception's own buffer, which dies
        // with the catch block; copy it out before inspecting.
        Buffer message;
        try {
            // A reload does not print the usage banner the startup path
            // emits, so the exception text is what the caller sees.
            Options::create(*pool, *Brand::generic(), argv, 3, OptionsLoad::Reload);
        } catch (Exception& error) {
            const StringView description = error.description();
            message.append(description.data(), description.length());
        }
        STD_INSIST(!message.empty());
        // raiseError prefixes the flag: "-lightScheme: unknown scheme:".
        STD_INSIST(StringView(message).search(StringView(u8"lightScheme")) != nullptr);
    }

    STD_TEST(CursorKeepSelectionFgFlag) {
        auto pool = ObjPool::fromMemory();
        char program[] = "st";
        char enabled[] = "-cursorKeepSelectionFg";
        char disabled[] = "+cursorKeepSelectionFg";
        char* defaults[] = {program, nullptr};
        char* on[] = {program, enabled, nullptr};
        char* off[] = {program, enabled, disabled, nullptr};
        STD_INSIST(!Options::create(*pool, *Brand::generic(), defaults, 1)->cursorKeepSelectionFg);
        STD_INSIST(Options::create(*pool, *Brand::generic(), on, 2)->cursorKeepSelectionFg);
        STD_INSIST(!Options::create(*pool, *Brand::generic(), off, 3)->cursorKeepSelectionFg);
    }

    STD_TEST(TabPositionFlag) {
        auto pool = ObjPool::fromMemory();
        char program[] = "st";
        char flag[] = "-tabPosition";
        char top[] = "top";
        char bottom[] = "bottom";
        char left[] = "left";
        char right[] = "right";
        char* defaults[] = {program, nullptr};
        char* atTop[] = {program, flag, top, nullptr};
        char* atBottom[] = {program, flag, bottom, nullptr};
        char* atLeft[] = {program, flag, left, nullptr};
        char* atRight[] = {program, flag, right, nullptr};
        STD_INSIST(Options::create(*pool, *Brand::generic(), defaults, 1)->tabPosition == TabPosition::Top);
        STD_INSIST(Options::create(*pool, *Brand::generic(), atTop, 3)->tabPosition == TabPosition::Top);
        STD_INSIST(Options::create(*pool, *Brand::generic(), atBottom, 3)->tabPosition == TabPosition::Bottom);
        STD_INSIST(Options::create(*pool, *Brand::generic(), atLeft, 3)->tabPosition == TabPosition::Left);
        STD_INSIST(Options::create(*pool, *Brand::generic(), atRight, 3)->tabPosition == TabPosition::Right);
    }

    STD_TEST(TabPositionConfigKey) {
        auto pool = ObjPool::fromMemory();
        Buffer config = writeTempConfig(StringView(u8"tabPosition = \"left\"\n"));
        char program[] = "st";
        char configOption[] = "-config";
        char* argv[] = {program, configOption, config.cStr(), nullptr};
        STD_INSIST(Options::create(*pool, *Brand::generic(), argv, 3)->tabPosition == TabPosition::Left);

        // The command line overrides the config file.
        char flag[] = "-tabPosition";
        char right[] = "right";
        char* overridden[] = {program, configOption, config.cStr(), flag, right, nullptr};
        STD_INSIST(Options::create(*pool, *Brand::generic(), overridden, 5)->tabPosition == TabPosition::Right);
    }

    STD_TEST(ConfigPathResolvesUnderHomeOrXdg) {
        auto pool = ObjPool::fromMemory();
        char program[] = "st";
        char* arguments[] = {program, nullptr};
        const char* const savedHome = getenv("HOME");
        const char* const savedXdg = getenv("XDG_CONFIG_HOME");
        Buffer homeCopy;
        Buffer xdgCopy;
        if (savedHome != nullptr) {
            homeCopy.append(savedHome, strlen(savedHome));
        }
        if (savedXdg != nullptr) {
            xdgCopy.append(savedXdg, strlen(savedXdg));
        }
        setenv("HOME", "/tmp/shitty-ut-home", 1);
        unsetenv("XDG_CONFIG_HOME");
        STD_INSIST(Options::create(*pool, *Brand::generic(), arguments, 1)->configPath == StringView(u8"/tmp/shitty-ut-home/.config/terminal/terminal.toml"));
        setenv("XDG_CONFIG_HOME", "/tmp/shitty-ut-xdg", 1);
        STD_INSIST(Options::create(*pool, *Brand::generic(), arguments, 1)->configPath == StringView(u8"/tmp/shitty-ut-xdg/terminal/terminal.toml"));
        if (savedHome != nullptr) {
            setenv("HOME", homeCopy.cStr(), 1);
        } else {
            unsetenv("HOME");
        }
        if (savedXdg != nullptr) {
            setenv("XDG_CONFIG_HOME", xdgCopy.cStr(), 1);
        } else {
            unsetenv("XDG_CONFIG_HOME");
        }
    }

    STD_TEST(SymbolFontTablesParseFromConfig) {
        auto pool = ObjPool::fromMemory();
        Buffer config = writeTempConfig(StringView(
            u8"font = [\"main\"]\n"
            u8"\n"
            u8"[[symbolFont]]\n"
            u8"font = \"pictograms\"\n"
            u8"\n"
            u8"[[symbolFont]]\n"
            u8"font = \"arrows\"\n"
            u8"first = 0x2190\n"
            u8"last = 0x21FF\n"
        ));
        char program[] = "st";
        char configOption[] = "-config";
        char* argv[] = {program, configOption, config.cStr(), nullptr};

        Options* const options = Options::create(*pool, *Brand::generic(), argv, 3);

        // A rangeless entry claims the three Private Use Areas.
        STD_INSIST(options->symbolFonts.length() == 4);
        STD_INSIST(options->symbolFonts[0].font == StringView(u8"pictograms"));
        STD_INSIST(options->symbolFonts[0].first == 0xE000);
        STD_INSIST(options->symbolFonts[0].last == 0xF8FF);
        STD_INSIST(options->symbolFonts[1].first == 0xF0000);
        STD_INSIST(options->symbolFonts[1].last == 0xFFFFD);
        STD_INSIST(options->symbolFonts[2].first == 0x100000);
        STD_INSIST(options->symbolFonts[2].last == 0x10FFFD);
        STD_INSIST(options->symbolFonts[3].font == StringView(u8"arrows"));
        STD_INSIST(options->symbolFonts[3].first == 0x2190);
        STD_INSIST(options->symbolFonts[3].last == 0x21FF);
        unlink(config.cStr());
    }

    STD_TEST(SymbolFontDropsHalfUnderstoodEntries) {
        auto pool = ObjPool::fromMemory();
        Buffer config = writeTempConfig(StringView(
            u8"[[symbolFont]]\n"
            u8"font = \"half\"\n"
            u8"first = 0xE000\n"
            u8"\n"
            u8"[[symbolFont]]\n"
            u8"font = \"inverted\"\n"
            u8"first = 10\n"
            u8"last = 5\n"
            u8"\n"
            u8"[[symbolFont]]\n"
            u8"glyph = \"typo\"\n"
            u8"font = \"typoed\"\n"
            u8"\n"
            u8"[[symbolFont]]\n"
            u8"font = 5\n"
            u8"\n"
            u8"[[symbolFont]]\n"
            u8"first = 65\n"
            u8"last = 90\n"
            u8"\n"
            u8"[[symbolFont]]\n"
            u8"font = \"good\"\n"
            u8"first = 65\n"
            u8"last = 90\n"
        ));
        char program[] = "st";
        char configOption[] = "-config";
        char* argv[] = {program, configOption, config.cStr(), nullptr};

        Options* const options = Options::create(*pool, *Brand::generic(), argv, 3);

        STD_INSIST(options->symbolFonts.length() == 1);
        STD_INSIST(options->symbolFonts[0].font == StringView(u8"good"));
        STD_INSIST(options->symbolFonts[0].first == 65);
        STD_INSIST(options->symbolFonts[0].last == 90);
        unlink(config.cStr());
    }

    // Every base parseCodepoint accepts, and every malformed shape the
    // sink warns about without aborting the rest of the config.
    STD_TEST(SymbolFontCodepointBasesAndMalformedShapes) {
        auto pool = ObjPool::fromMemory();
        Buffer config = writeTempConfig(StringView(
            u8"[[symbolFont]]\n"
            u8"font = \"octal\"\n"
            u8"first = 0o100\n"
            u8"last = 0o101\n"
            u8"\n"
            u8"[[symbolFont]]\n"
            u8"font = \"binary\"\n"
            u8"first = 0b1000001\n"
            u8"last = 0b1000010\n"
            u8"\n"
            u8"[[symbolFont]]\n"
            u8"font = \"plus\"\n"
            u8"first = +65\n"
            u8"last = +90\n"
            u8"\n"
            u8"[[symbolFont]]\n"
            u8"font = \"upper\"\n"
            u8"first = 0xE000\n"
            u8"last = 0xE0FF\n"
            u8"\n"
            u8"[[symbolFont]]\n"
            u8"font = \"grouped\"\n"
            u8"first = 0xE_000\n"
            u8"last = 70\n"
            u8"\n"
            u8"[[symbolFont]]\n"
            u8"font = \"overflowing\"\n"
            u8"first = 9999999999\n"
            u8"last = 70\n"
            u8"\n"
            u8"[[symbolFont]]\n"
            u8"font = \"listed\"\n"
            u8"first = [65]\n"
            u8"\n"
            u8"[[symbolFont]]\n"
            u8"font = { name = \"tabled\" }\n"
            u8"\n"
            u8"[[symbolFont]]\n"
            u8"dotted.key = 1\n"
            u8"font = \"dotted\"\n"
            u8"\n"
            u8"[symbolFont]\n"
            u8"font = \"single-table\"\n"
        ));
        char program[] = "st";
        char configOption[] = "-config";
        char* argv[] = {program, configOption, config.cStr(), nullptr};

        Options* const options = Options::create(*pool, *Brand::generic(), argv, 3);

        STD_INSIST(options->symbolFonts.length() == 4);
        STD_INSIST(options->symbolFonts[0].font == StringView(u8"octal"));
        STD_INSIST(options->symbolFonts[0].first == 0100);
        STD_INSIST(options->symbolFonts[0].last == 0101);
        STD_INSIST(options->symbolFonts[1].font == StringView(u8"binary"));
        STD_INSIST(options->symbolFonts[1].first == 65);
        STD_INSIST(options->symbolFonts[1].last == 66);
        STD_INSIST(options->symbolFonts[2].font == StringView(u8"plus"));
        STD_INSIST(options->symbolFonts[2].first == 65);
        STD_INSIST(options->symbolFonts[2].last == 90);
        STD_INSIST(options->symbolFonts[3].font == StringView(u8"upper"));
        STD_INSIST(options->symbolFonts[3].first == 0xE000);
        STD_INSIST(options->symbolFonts[3].last == 0xE0FF);
        unlink(config.cStr());
    }

    STD_TEST(CreatedInstancesOwnTheirParsedLists) {
        auto pool = ObjPool::fromMemory();
        char program[] = "st";
        char config[] = "-config";
        char emptyConfig[] = "/dev/null";
        char font[] = "-font";
        char firstName[] = "first-font";
        char secondName[] = "second-font";
        char* firstArgv[] = {program, config, emptyConfig, font, firstName, nullptr};
        char* secondArgv[] = {program, config, emptyConfig, font, secondName, nullptr};

        Options* const first = Options::create(*pool, *Brand::generic(), firstArgv, 5);
        Options* const second = Options::create(*pool, *Brand::generic(), secondArgv, 5);

        STD_INSIST(first->fontnames.length() == 1);
        STD_INSIST(second->fontnames.length() == 1);
        STD_INSIST(first->fontnames[0] == StringView(u8"first-font"));
        STD_INSIST(second->fontnames[0] == StringView(u8"second-font"));
        STD_INSIST(firstArgv[1] == nullptr);
        STD_INSIST(secondArgv[1] == nullptr);
    }
}
