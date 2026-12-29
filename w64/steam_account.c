/* Steam in a 64-bit iOS app for a player who owns the game: Steam on the Mac confirmed it during the build, and the app
   keeps that profile in the Keychain (ios/SteamProfile.m). There is no Steam client on the device, so everything is
   answered as Steam does offline: the player is known and owns this game, and there are no friends, achievements, cloud
   saves or servers. Its add-ons are answered as Steam on the Mac did then. No ticket is made up, so a server that asks Steam refuses the player.
   Without a profile nothing here is used, and w64/steam_none.c answers that there is no Steam. */
#include "w64.h"
#include <TargetConditionals.h>
#if TARGET_OS_IOS && __has_include("steam_answers.h")
#include "steam_answers.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
uint64_t pe2_ios_steam_id(void);
int pe2_ios_steam_dlc(uint32_t app);                     /* 1: owned, 2: and its files are here */
int pe2_ios_steam_dlc_at(int i, uint32_t *app, const char **name);
uint32_t pe2_ios_steam_depot(int i), pe2_ios_steam_build(void);
#include "install_path.h"
extern const uint32_t pe2_ios_steam_appid;
void *w64_steam_interface(const char *version);

static WINAPI64 uint64_t sa_nothing(void *self) { return 0; }
static WINAPI64 double sa_no_number(void *self) { return 0; }
static WINAPI64 const char *sa_no_text(void *self) { return ""; }
static WINAPI64 const char *sa_english(void *self) { return "english"; }
static WINAPI64 uint64_t sa_yes(void *self) { return 1; }
static WINAPI64 uint64_t sa_one(void *self) { return 1; }
static WINAPI64 uint32_t sa_app_id(void *self) { return pe2_ios_steam_appid; }
static WINAPI64 uint64_t sa_this_app(void *self, uint32_t app) { return app == pe2_ios_steam_appid; }
static WINAPI64 void *sa_steam_id(void *self, uint64_t *id) { *id = pe2_ios_steam_id(); return id; }
static WINAPI64 uint32_t sa_no_ticket(void *self, void *to, int32_t room, uint32_t *length) { if (length) *length = 0; return 0; }
static WINAPI64 void *sa_interface0(void *self, const char *v) { return w64_steam_interface(v); }
static WINAPI64 void *sa_interface1(void *self, int32_t pipe, const char *v) { return w64_steam_interface(v); }
static WINAPI64 void *sa_interface2(void *self, int32_t user, int32_t pipe, const char *v) { return w64_steam_interface(v); }
#define EMPTY_STRUCT(n) static WINAPI64 void *sa_struct##n(void *self, void *to) { memset(to, 0, n); return to; }
STEAM_STRUCTS(EMPTY_STRUCT)
#define STEAM_ANSWERS
#undef STEAM_STRUCTS
#include "steam_answers.h"

/* The add-ons and what is installed. The generated tables answer nothing for them, so an ISteamApps gets a copy of its table
   with these. Their places are the same in every version that has them. W64_STEAM_TRACE=1 logs each question. */
static int asked(const char *what, uint32_t app, int answer) { static int on = -1; if (on < 0) on = getenv("W64_STEAM_TRACE") != 0; if (on) fprintf(stderr, "steam: %s(%u) = %d\n", what, app, answer); return answer; }
static WINAPI64 uint64_t sa_dlc_here(void *self, uint32_t app) { return (uint64_t)asked("BIsDlcInstalled", app, pe2_ios_steam_dlc(app) == 2); }
static WINAPI64 uint64_t sa_dlc_count(void *self) { uint32_t app; const char *name; int n = 0; while (pe2_ios_steam_dlc_at(n, &app, &name)) n++; return (uint64_t)n; }
static WINAPI64 uint64_t sa_owned(void *self, uint32_t app) { return (uint64_t)asked("BIsSubscribedApp", app, app == pe2_ios_steam_appid || pe2_ios_steam_dlc(app)); }
static WINAPI64 uint64_t sa_installed(void *self, uint32_t app) { return (uint64_t)asked("BIsAppInstalled", app, app == pe2_ios_steam_appid || pe2_ios_steam_dlc(app) == 2); }
static WINAPI64 uint32_t sa_depots(void *self, uint32_t app, uint32_t *to, uint32_t room) {
    uint32_t n = 0, d; if (app == pe2_ios_steam_appid && to) while (n < room && (d = pe2_ios_steam_depot((int)n))) to[n++] = d; return (uint32_t)asked("GetInstalledDepots", app, (int)n); }
static WINAPI64 uint32_t sa_build(void *self) { return pe2_ios_steam_build(); }
/* the folder with everything of the game, in which its program may be deeper; an add-on's files are there too */
static WINAPI64 uint32_t sa_folder(void *self, uint32_t app, char *to, uint32_t room) {
    const char *at = w64_install_dir(); int ok = (app == pe2_ios_steam_appid || pe2_ios_steam_dlc(app) == 2); asked("GetAppInstallDir", app, ok); if (to && room) strlcpy(to, ok ? at : "", room); return ok ? (uint32_t)strlen(at) + 1 : 0; }
static WINAPI64 uint64_t sa_dlc_at(void *self, int32_t i, uint32_t *to, int8_t *sold, char *name, int32_t room) {
    uint32_t app; const char *n; if (!pe2_ios_steam_dlc_at(i, &app, &n)) return 0;
    if (to) *to = app; if (sold) *sold = 1; if (name && room > 0) strlcpy(name, n, (size_t)room); return 1; }
/* Flat Steamworks bindings use the same recorded installation and ownership
   as the C++ interface. A stale interface cannot access a closed profile. */
uint64_t w64_profile_user(void *self);
W64(steam_api64, SteamAPI_ISteamApps_GetDLCCount, int32_t, void *self) {
    return w64_profile_user(self) ? (int32_t)sa_dlc_count(self) : 0;
}
W64(steam_api64, SteamAPI_ISteamApps_BGetDLCDataByIndex, int8_t, void *self, int32_t i, uint32_t *app, int8_t *available, char *name, int32_t room) {
    return w64_profile_user(self) && i >= 0 && sa_dlc_at(self, i, app, available, name, room);
}
W64(steam_api64, SteamAPI_ISteamApps_BIsDlcInstalled, int8_t, void *self, uint32_t app) {
    return w64_profile_user(self) && sa_dlc_here(self, app);
}
W64(steam_api64, SteamAPI_ISteamApps_BIsSubscribedApp, int8_t, void *self, uint32_t app) {
    return w64_profile_user(self) && sa_owned(self, app);
}
W64(steam_api64, SteamAPI_ISteamApps_BIsAppInstalled, int8_t, void *self, uint32_t app) {
    return w64_profile_user(self) && sa_installed(self, app);
}
W64(steam_api64, SteamAPI_ISteamApps_GetAppBuildId, int32_t, void *self) {
    return w64_profile_user(self) ? (int32_t)sa_build(self) : 0;
}
static void *const *with_addons(const char *version, void *const *from) {
    static const struct { char v; int methods; } known[] = {{'3', 8}, {'4', 14}, {'5', 20}, {'6', 22}, {'7', 24}, {'8', 33}, {'9', 35}}; static void *made[7][35];
    if (strncmp(version, "STEAMAPPS_INTERFACE_VERSION00", 29)) return from;
    for (int i = 0; i < 7; i++) if (known[i].v == version[29]) { void **t = made[i]; if (t[7]) return t;
        for (int k = 0; k < known[i].methods; k++) if (k != 7) t[k] = from[k];
        if (known[i].methods > 11) { t[10] = (void *)sa_dlc_count; t[11] = (void *)sa_dlc_at; }
        if (known[i].v >= '5') { t[17] = (void *)sa_depots; t[18] = (void *)sa_folder; t[19] = (void *)sa_installed; } if (known[i].v >= '7') t[23] = (void *)sa_build;
        t[6] = (void *)sa_owned; t[7] = (void *)sa_dlc_here; return t; }
    return from; }

enum { interfaces = sizeof sa_interfaces / sizeof *sa_interfaces };
void *w64_steam_interface(const char *version) {
    static struct { void *const *vtable; void *room[4]; } objects[interfaces];
    if (!version || !pe2_ios_steam_id()) return 0;
    for (int i = 0; i < interfaces; i++) if (!strcmp(sa_interfaces[i].name, version)) {
        objects[i].vtable = with_addons(version, sa_interfaces[i].vtable);
        return &objects[i];
    }
    fprintf(stderr, "steam: %s is not known here\n", version);
    return 0;
}
#elif TARGET_OS_IOS
void *w64_steam_interface(const char *version) { return 0; }
#endif
