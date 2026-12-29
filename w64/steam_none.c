/* steam_api64.dll in an iOS app, where there is no Steam client. A game built with the owner's Steam account
   (--steam account) starts Steam and gets the interfaces of w64/steam_account.c. In any other, starting Steam fails,
   nothing is owned and nobody is signed in, as on a PC without Steam. The program decides what to do about it. The
   build leaves the program's own copy out (tools/build_ios.py), because it has no client to talk to here. */
#include "w64.h"
#include <TargetConditionals.h>
#if TARGET_OS_IOS
#include <stdio.h>
#include <string.h>
#define NO_CLIENT 2   /* k_ESteamAPIInitResult_NoSteamClient */
uint64_t pe2_ios_steam_id(void);                       /* ios/SteamProfile.m */
void *w64_steam_interface(const char *version);        /* w64/steam_account.c */
static int g_started;
static int start(void) {
    if (pe2_ios_steam_id()) return g_started = 1;
    static int n; if (!n++) fprintf(stderr, "steam: there is no Steam client on this device; SteamAPI_Init fails\n");
    return 0;
}
W64(steam_api64, SteamAPI_Init, int8_t, void) { return start(); }
W64(steam_api64, SteamAPI_InitSafe, int8_t, void) { return start(); }
W64(steam_api64, SteamAPI_InitFlat, int32_t, char *err) { if (err) *err = 0; return start() ? 0 : NO_CLIENT; }
W64(steam_api64, SteamInternal_SteamAPI_Init, int32_t, const char *versions, char *err) { if (err) *err = 0; return start() ? 0 : NO_CLIENT; }
/* "yes" means Steam is starting the program again and this copy should quit; nothing here could start it again */
W64(steam_api64, SteamAPI_RestartAppIfNecessary, int8_t, uint32_t app) { return 0; }
W64(steam_api64, SteamAPI_IsSteamRunning, int8_t, void) { return g_started; }
W64(steam_api64, SteamAPI_Shutdown, void, void) { g_started = 0; }
W64(steam_api64, SteamAPI_RunCallbacks, void, void) {}
W64(steam_api64, SteamAPI_ReleaseCurrentThreadMemory, void, void) {}
W64(steam_api64, SteamAPI_RegisterCallback, void, void *cb, int32_t id) {}
W64(steam_api64, SteamAPI_UnregisterCallback, void, void *cb) {}
W64(steam_api64, SteamAPI_RegisterCallResult, void, void *cb, uint64_t call) {}
W64(steam_api64, SteamAPI_UnregisterCallResult, void, void *cb, uint64_t call) {}
W64(steam_api64, SteamAPI_GetHSteamUser, int32_t, void) { return g_started; }
W64(steam_api64, SteamAPI_GetHSteamPipe, int32_t, void) { return g_started; }
W64(steam_api64, SteamAPI_ManualDispatch_Init, void, void) {}
W64(steam_api64, SteamAPI_ManualDispatch_RunFrame, void, int32_t pipe) {}
W64(steam_api64, SteamAPI_ManualDispatch_GetNextCallback, int8_t, int32_t pipe, void *msg) { return 0; }
W64(steam_api64, SteamAPI_ManualDispatch_FreeLastCallback, void, int32_t pipe) {}
/* the game's data: its function that fetches the interfaces, the start of Steam it did so for, and the interfaces */
W64(steam_api64, SteamInternal_ContextInit, void *, void **data) {
    if (!g_started) return 0;
    if (data[1] != (void *)1) { if (data[0]) GCALL(uint64_t, data[0], 1, data + 2); data[1] = (void *)1; }
    return data + 2;
}
W64(steam_api64, SteamInternal_CreateInterface, void *, const char *version) { return g_started ? w64_steam_interface(version) : 0; }
W64(steam_api64, SteamInternal_FindOrCreateUserInterface, void *, int32_t user, const char *version) { return g_started ? w64_steam_interface(version) : 0; }
W64(steam_api64, SteamInternal_FindOrCreateGameServerInterface, void *, int32_t user, const char *version) { return 0; }
/* The flat C API asks the client for the same versioned user interfaces.
   Only the current local user and pipe are available in this provider. */
static void *client_interface(void *client, int32_t user, int32_t pipe, const char *version) {
    if (!g_started || !client || user != g_started || pipe != g_started) return NULL;
    return w64_steam_interface(version);
}
#define STEAM_GET(kind) \
    W64(steam_api64, SteamAPI_ISteamClient_GetISteam##kind, void *, void *client, int32_t user, int32_t pipe, const char *version) \
    { return client_interface(client, user, pipe, version); }
STEAM_GET(User)
STEAM_GET(Friends)
STEAM_GET(Matchmaking)
STEAM_GET(MatchmakingServers)
STEAM_GET(GenericInterface)
STEAM_GET(UserStats)
STEAM_GET(Apps)
STEAM_GET(Networking)
STEAM_GET(RemoteStorage)
STEAM_GET(Screenshots)
STEAM_GET(GameSearch)
STEAM_GET(HTTP)
STEAM_GET(Controller)
STEAM_GET(UGC)
STEAM_GET(AppList)
STEAM_GET(Music)
STEAM_GET(MusicRemote)
STEAM_GET(HTMLSurface)
STEAM_GET(Inventory)
STEAM_GET(Video)
STEAM_GET(ParentalSettings)
STEAM_GET(Input)
STEAM_GET(Parties)
STEAM_GET(RemotePlay)
#undef STEAM_GET
W64(steam_api64, SteamAPI_ISteamClient_GetISteamUtils, void *, void *client, int32_t pipe, const char *version) {
    return client_interface(client, g_started, pipe, version);
}
/* These flat functions return scalar values. The C++ GetSteamID method
   instead receives a hidden return buffer for its CSteamID. */
extern const uint32_t pe2_ios_steam_appid;
uint64_t w64_profile_user(void *self) {
    return self && g_started ? pe2_ios_steam_id() : 0;
}
W64(steam_api64, SteamAPI_ISteamUser_GetSteamID, uint64_t, void *self) { return w64_profile_user(self); }
W64(steam_api64, SteamAPI_ISteamUser_BLoggedOn, int8_t, void *self) { return w64_profile_user(self) != 0; }
W64(steam_api64, SteamAPI_ISteamUser_GetHSteamUser, int32_t, void *self) { return w64_profile_user(self) ? g_started : 0; }
W64(steam_api64, SteamAPI_ISteamUtils_GetAppID, uint32_t, void *self) { return w64_profile_user(self) ? pe2_ios_steam_appid : 0; }
/* An offline profile has no source for current server statistics. */
W64(steam_api64, SteamAPI_ISteamUserStats_RequestCurrentStats, int8_t, void *self) { return 0; }
/* Match the offline interface tables. No client emits warnings or publishes
   presence, and no cloud files are available to enumerate. */
W64(steam_api64, SteamAPI_ISteamClient_SetWarningMessageHook, void, void *self, void *hook) {}
W64(steam_api64, SteamAPI_ISteamRemoteStorage_GetFileCount, int32_t, void *self) { return 0; }
W64(steam_api64, SteamAPI_ISteamFriends_SetRichPresence, int8_t, void *self, const char *key, const char *value) { return 0; }
W64(steam_api64, SteamAPI_ISteamFriends_ClearRichPresence, void, void *self) {}
W64(steam_api64, SteamAPI_ISteamUtils_IsOverlayEnabled, int8_t, void *self) { return 0; }
W64(steam_api64, SteamAPI_ISteamUtils_SetOverlayNotificationPosition, void, void *self, int32_t position) {}
W64(steam_api64, SteamAPI_ISteamUtils_SetOverlayNotificationInset, void, void *self, int32_t x, int32_t y) {}
W64(steam_api64, SteamAPI_ISteamFriends_GetPersonaName, const char *, void *self) { return ""; }
W64(steam_api64, SteamAPI_ISteamFriends_GetSmallFriendAvatar, int32_t, void *self, uint64_t id) { return 0; }
W64(steam_api64, SteamAPI_ISteamFriends_GetMediumFriendAvatar, int32_t, void *self, uint64_t id) { return 0; }
W64(steam_api64, SteamAPI_ISteamFriends_GetLargeFriendAvatar, int32_t, void *self, uint64_t id) { return 0; }
W64(steam_api64, SteamAPI_ISteamRemoteStorage_IsCloudEnabledForAccount, int8_t, void *self) { return 0; }
W64(steam_api64, SteamAPI_ISteamRemoteStorage_IsCloudEnabledForApp, int8_t, void *self) { return 0; }
W64(steam_api64, SteamAPI_ISteamRemoteStorage_GetQuota, int8_t, void *self, uint64_t *total, uint64_t *free_bytes) {
    if (total) *total = 0;
    if (free_bytes) *free_bytes = 0;
    return 0;
}
#endif
