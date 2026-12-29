/* The add-on answers of w64/steam_account.c, through the table a game calls. */
#include "../../w64/steam_account.c"
#include "../../w64/steam_none.c"
#undef NDEBUG
#include <assert.h>
uint64_t a64_call64(uint64_t fn, int n, const uint64_t *args) { assert(0); return 0; }
const uint32_t pe2_ios_steam_appid = 100;
static uint64_t profile;
uint64_t pe2_ios_steam_id(void) { return profile; }
int pe2_ios_steam_dlc(uint32_t app) { return app == 101 ? 2 : app == 102 ? 1 : 0; }
int pe2_ios_steam_dlc_at(int i, uint32_t *app, const char **name) { if (i < 0 || i > 2) return 0; *app = 101 + (uint32_t)i; *name = "Campaign"; return 1; }
uint32_t pe2_ios_steam_depot(int i) { return i < 2 ? 7 + (uint32_t)i : 0; }
uint32_t pe2_ios_steam_build(void) { return 55; }

int main(void) {
    const char *apps = "STEAMAPPS_INTERFACE_VERSION008";
    assert(!w_steam_api64_SteamAPI_Init());
    assert(!w_steam_api64_SteamAPI_ISteamClient_GetISteamApps((void *)1, 1, 1, apps));
    profile = 0x123456789abcdef0ull;
    assert(w_steam_api64_SteamAPI_Init());
    void *client = w_steam_api64_SteamInternal_CreateInterface("SteamClient017");
    assert(client && w_steam_api64_SteamAPI_ISteamClient_GetISteamApps(client, 1, 1, apps) == w64_steam_interface(apps));
    assert(!w_steam_api64_SteamAPI_ISteamClient_GetISteamApps(client, 0, 1, apps));
    assert(!w_steam_api64_SteamAPI_ISteamClient_GetISteamApps(client, 1, 2, apps));
    void *user = w_steam_api64_SteamAPI_ISteamClient_GetISteamUser(client, 1, 1, "SteamUser019");
    void *utils = w_steam_api64_SteamAPI_ISteamClient_GetISteamUtils(client, 1, "SteamUtils009");
    assert(w_steam_api64_SteamAPI_ISteamUser_GetSteamID(user) == profile);
    assert(w_steam_api64_SteamAPI_ISteamUser_BLoggedOn(user));
    assert(w_steam_api64_SteamAPI_ISteamUtils_GetAppID(utils) == pe2_ios_steam_appid);
    void *items = w64_steam_interface(apps);
    assert(w_steam_api64_SteamAPI_ISteamApps_GetDLCCount(items) == 3);
    assert(w_steam_api64_SteamAPI_ISteamApps_BIsSubscribedApp(items, 102));
    assert(!w_steam_api64_SteamAPI_ISteamApps_BIsDlcInstalled(items, 102));
    assert(!w_steam_api64_SteamAPI_ISteamApps_BIsSubscribedApp(items, 103));
    assert(w_steam_api64_SteamAPI_ISteamApps_BIsDlcInstalled(items, 101));
    assert(!w_steam_api64_SteamAPI_ISteamUserStats_RequestCurrentStats(items));
    w_steam_api64_SteamAPI_ISteamClient_SetWarningMessageHook(client, NULL);
    assert(!w_steam_api64_SteamAPI_ISteamRemoteStorage_GetFileCount(items));
    assert(!w_steam_api64_SteamAPI_ISteamFriends_SetRichPresence(items, "status", "Playing"));
    w_steam_api64_SteamAPI_ISteamFriends_ClearRichPresence(items);
    assert(!w_steam_api64_SteamAPI_ISteamUtils_IsOverlayEnabled(utils));
    assert(!*w_steam_api64_SteamAPI_ISteamFriends_GetPersonaName(items));
    assert(!w_steam_api64_SteamAPI_ISteamFriends_GetLargeFriendAvatar(items, profile));
    assert(!w_steam_api64_SteamAPI_ISteamRemoteStorage_IsCloudEnabledForAccount(items));
    assert(!w_steam_api64_SteamAPI_ISteamRemoteStorage_IsCloudEnabledForApp(items));
    uint64_t total = 1, space = 1;
    assert(!w_steam_api64_SteamAPI_ISteamRemoteStorage_GetQuota(items, &total, &space) && !total && !space);
    w_steam_api64_SteamAPI_Shutdown();
    assert(!w_steam_api64_SteamAPI_ISteamUser_GetSteamID(user));
    assert(!w_steam_api64_SteamAPI_ISteamUtils_GetAppID(utils));
    assert(!w_steam_api64_SteamAPI_ISteamApps_GetDLCCount(items));
    assert(!w_steam_api64_SteamAPI_ISteamClient_GetISteamApps(client, 1, 1, apps));
    for (char v = '3'; v <= '9'; v++) {
        char name[] = "STEAMAPPS_INTERFACE_VERSION000"; name[29] = v; void *o = w64_steam_interface(name); assert(o && o == w64_steam_interface(name)); void **t = *(void ***)o;
#define M(i, ...) ((WINAPI64 int8_t (*)(void *, __VA_ARGS__))t[i])
        assert(M(6, uint32_t)(o, 100) && M(6, uint32_t)(o, 101) && M(6, uint32_t)(o, 102) && !M(6, uint32_t)(o, 103) && !M(6, uint32_t)(o, 5));
        assert(!M(7, uint32_t)(o, 100) && M(7, uint32_t)(o, 101) && !M(7, uint32_t)(o, 102) && !M(7, uint32_t)(o, 103)); if (v == '3') continue;
        uint32_t id = 0; int8_t sold = 0; char n[5] = "...."; assert(((WINAPI64 int32_t (*)(void *))t[10])(o) == 3);
        assert(M(11, int32_t, uint32_t *, int8_t *, char *, int32_t)(o, 2, &id, &sold, n, 5) && id == 103 && sold && !strcmp(n, "Camp")); assert(!M(11, int32_t, uint32_t *, int8_t *, char *, int32_t)(o, 3, &id, &sold, n, 5)); if (v == '4') continue;
        uint32_t d[3] = {0}; char at[16]; uint32_t (WINAPI64 *depots)(void *, uint32_t, uint32_t *, uint32_t) = t[17], (WINAPI64 *folder)(void *, uint32_t, char *, uint32_t) = t[18];
        assert(depots(o, 100, d, 3) == 2 && d[0] == 7 && d[1] == 8 && depots(o, 100, d, 1) == 1 && !depots(o, 5, d, 3) && !depots(o, 100, 0, 3));
        assert(folder(o, 101, at, 16) == 9 && !strcmp(at, "C:\\daisy") && !folder(o, 102, at, 16) && !*at); assert(M(19, uint32_t)(o, 100) && M(19, uint32_t)(o, 101) && !M(19, uint32_t)(o, 102));
        if (v >= '7') assert(((WINAPI64 int32_t (*)(void *))t[23])(o) == 55); }
    void **last = *(void ***)w64_steam_interface("STEAMAPPS_INTERFACE_VERSION008"); for (int i = 0; i < 33; i++) assert(last[i]);
    puts("passed"); return 0; }
