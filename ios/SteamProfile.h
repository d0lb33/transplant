/* The Steam profile of the game's owner: what Steam on the Mac confirmed during the build. ios/SteamProfile.m */
#import <Foundation/Foundation.h>
extern const uint32_t pe2_ios_steam_appid;
/* The profile in the Keychain, or else the one in the app, which is then kept in the Keychain. nil: none for this game. */
NSDictionary *daisy_steam_profile(BOOL *stored);
/* An add-on of the game, as Steam on the Mac answered. 0: not the player's (or unknown), 1: owned, 2: owned and its files are here */
int pe2_ios_steam_dlc(uint32_t app);
/* the i-th add-on that Steam lists, owned or not. 0: there is none. name stays valid. */
int pe2_ios_steam_dlc_at(int i, uint32_t *app, const char **name);
/* The i-th depot in the game's folder by Steam's own record, 0 after the last; and the build of the game, 0 when unknown */
uint32_t pe2_ios_steam_depot(int i);
uint32_t pe2_ios_steam_build(void);
OSStatus daisy_steam_keep(NSDictionary *profile);
uint64_t pe2_ios_steam_id(void);          /* the owner's Steam ID, or 0 without a profile (64-bit games) */
