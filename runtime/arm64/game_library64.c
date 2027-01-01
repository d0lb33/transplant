/* game_library.c for a 64-bit game: what of game.dylib is not the game. tools/build_library.py links it with what
   tools/build_ios.py generated for the game: mods.c, ios_app64_config.c and the translated modules. */
#include "w64/w64.h"
#include "../game_variant64.h"
#define A64_PINNED_REGS 1
#define GUEST64 1
#include "x86cpu.h"

A64_WAYS;
#include "game_stubs.h"

extern const w64_mod *const app_mods[];
extern const char *const app_standins[];
extern const char app_a64[], app_late[];
extern const char *daisy64_ios_app_name, *daisy64_ios_sub, *daisy64_ios_args;
extern int w64_offline;
extern const unsigned pe2_ios_steam_appid;
extern void a64lift_begin(void), a64lift_end(void);
static void drop_lock(const void *cpu) { a64_ulock_drop_mine(cpu); }

__attribute__((visibility("default"))) const daisy_game64 *daisy_game64_entry(const daisy_engine *engine, uint32_t size) {
    static daisy_game64 g;
    if (size != sizeof daisy_engine_calls) return 0;
    daisy_engine_calls = *engine;
    g = (daisy_game64){DAISY_GAME64_MAGIC, sizeof g, DAISY_ABI, app_mods, app_a64, app_standins, app_late, &daisy64_ios_app_name, &daisy64_ios_sub,
                       &daisy64_ios_args, &pe2_ios_steam_appid, &w64_offline, a64_ways, (const void *)a64lift_begin, (const void *)a64lift_end, drop_lock};
#ifdef DAISY_PROVIDERS64
    static daisy_variant64 v;
    g.size = sizeof v;
    v = (daisy_variant64){g, &daisy_providers64};
    return &v.game;
#else
    return &g;
#endif
}
