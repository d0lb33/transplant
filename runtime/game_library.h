/* A game as a library of its own, for the app that holds many (ios/Library.m, tools/build_library.py).
 *
 * Everywhere else the translated game is linked into the app. Here the app carries only the runtime, and game.dylib carries
 * what tools/build_ios.py generates for one game: its translated code and its manifest. The library needs no symbol of the
 * app, because the app's executable is not always the process's (LiveContainer). They meet in daisy_game_entry.
 *
 * The app is compiled with this file in front of every source (GCC_PREFIX_HEADER). It turns the names the manifest defines
 * into what the loaded game says they are, in declarations and uses alike, so the runtime's own sources and the headers that
 * translated code is compiled with stay as they are. */
#pragma once
#include <stdint.h>

#define DAISY_GAME_MAGIC 0x54504731u    /* TPG1. A change of either struct below needs another */

#ifdef DAISY_LIBRARY_HOST
#define pe2_modules         (*daisy_modules_at)
#define pe2_api_args        (*daisy_api_args_at)
#define pe2_napi_args       (*daisy_napi_args_at)
#define pe2_program_exe     (*daisy_program_exe_at)
#define pe2_ios_app_name    (*daisy_app_name_at)
#define pe2_ios_steam_appid (*daisy_steam_appid_at)
#define pe2_ios_movies_dir  (*daisy_movies_dir_at)
#define pe2_ios_bundle_id   (*daisy_bundle_id_at)
#define pe2_ios_args        (*daisy_args_at)
#define a64_ways            (*daisy_ways_at)
/* 64-bit games. Their runtime (w64/) is one closed object in the app, so its daisy_ways_at is another than the one above */
#define app_mods            (*daisy64_mods_at)
#define app_a64             (*daisy64_a64_at)
#define app_standins        (*daisy64_standins_at)
#define app_late            (*daisy64_late_at)
#define w64_offline         (*daisy64_offline_at)
#define daisy64_ios_sub      (*daisy64_sub_at)
#define daisy64_ios_app_name (*daisy_app_name_at)
#define daisy64_ios_args     (*daisy_args_at)
#ifdef __OBJC__
/* The game's own folder once one is chosen: what a build of one game has in its app. */
#import <Foundation/Foundation.h>
@interface NSBundle (DaisyLibrary)
@property(class, readonly) NSBundle *daisyGameBundle;
@end
#define mainBundle daisyGameBundle
#endif
#endif

/* what translated code calls. runtime/arm64/game_library.c has these in this order */
typedef struct daisy_engine {
    void *leave, *safepoint, *spin, *unimpl, *trap, *cpuid, *rdtsc;
} daisy_engine;

typedef struct {
    uint32_t magic, size;
    uint64_t abi;                       /* of the headers it was compiled with (DAISY_ABI); the app has its own to compare */
    const void *modules, *api_args;
    const uint32_t *napi_args, *steam_appid;
    const char **program_exe, **app_name, **movies_dir, **bundle_id, **args;
    void *ways;                         /* where each address leads (runtime/arm64/pinned.h), filled by the runtime */
} daisy_game;

typedef const daisy_game *(*daisy_game_entry_fn)(const daisy_engine *engine, uint32_t size);
#define DAISY_GAME_ENTRY "daisy_game_entry"

/* the same of a 64-bit game (runtime/arm64/game_library64.c) */
#define DAISY_GAME64_MAGIC 0x54504761u  /* TPGa */
typedef struct {
    uint32_t magic, size;
    uint64_t abi;
    const void *mods, *a64, *standins, *late;       /* mods.c of the build */
    const char **app_name, **sub, **args;
    const uint32_t *steam_appid;
    const int *offline;
    void *ways;
    const void *code, *code_end;        /* its translated code, for a fault in it */
    void (*drop_lock)(const void *cpu); /* x86cpu.h a64_ulock_drop_mine: the lock is the library's own */
} daisy_game64;
typedef const daisy_game64 *(*daisy_game64_entry_fn)(const daisy_engine *engine, uint32_t size);
#define DAISY_GAME64_ENTRY "daisy_game64_entry"
