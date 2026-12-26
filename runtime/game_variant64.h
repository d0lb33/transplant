#pragma once
#include "game_library.h"
#include "../w64/providers.h"

/* Extend only a custom game's entry. Older apps reject its size. A new app still accepts
   the exact original entry and ABI digest for every existing game. */
typedef struct {
    daisy_game64 game;
    const w64_providers *providers;
} daisy_variant64;
