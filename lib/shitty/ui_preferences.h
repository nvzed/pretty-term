// Copyright (C) 2026 Shitty team. MIT licensed.
#pragma once

#include <std/sym/s_map.h>

struct Composer;
namespace stl {
    class ObjPool;
}

void loadNativePreferences(stl::StringView path, stl::ObjPool& pool, stl::SymbolMap<stl::StringView>& values);
void showNativePreferences(Composer& composer);
