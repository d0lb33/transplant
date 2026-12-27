/* The Steam profile of the game's owner, for 32-bit games (ios/steam_ios.m) and 64-bit ones (w64/steam_account.c).
 * tools/steam_ios_helper.py asks Steam on the Mac whether the signed-in account owns the game, and only then puts
 * SteamProfile.plist in the app. The first launch keeps it in this device's Keychain. */
#import "SteamProfile.h"
#import <Security/Security.h>
#include <stdio.h>

static NSDictionary *item(void) {
    return @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: NSBundle.mainBundle.bundleIdentifier ?: @"local.daisy.ios",
        (__bridge id)kSecAttrAccount: [NSString stringWithFormat:@"DaisySteamProfile-%u", pe2_ios_steam_appid],
    };
}

static NSDictionary *checked(NSData *data) {
    id doc = data ? [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:NULL error:nil] : nil;
    if (!pe2_ios_steam_appid || ![doc isKindOfClass:NSDictionary.class]) return nil;
    if (![doc[@"app_id"] isEqual:@(pe2_ios_steam_appid)] || ![doc[@"owned"] isEqual:@YES]) return nil;
    if (![doc[@"low"] isKindOfClass:NSNumber.class] || ![doc[@"high"] isKindOfClass:NSNumber.class]) return nil;
    if (![doc[@"high"] unsignedIntValue] ||
        [doc[@"low"] unsignedLongLongValue] > UINT32_MAX ||
        [doc[@"high"] unsignedLongLongValue] > UINT32_MAX) return nil;
    return doc;
}

OSStatus daisy_steam_keep(NSDictionary *doc) {
    NSMutableDictionary *profile = [@{@"app_id": @(pe2_ios_steam_appid), @"owned": @YES, @"low": doc[@"low"], @"high": doc[@"high"]} mutableCopy];
    for (NSString *k in @[@"dlc", @"depots", @"build"]) if (doc[k]) profile[k] = doc[k];
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:profile format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    if (!data) return errSecDecode;
    NSMutableDictionary *add = [item() mutableCopy];
    add[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly;
    add[(__bridge id)kSecValueData] = data;
    OSStatus st = SecItemAdd((__bridge CFDictionaryRef)add, NULL);
    if (st == errSecDuplicateItem)
        st = SecItemUpdate((__bridge CFDictionaryRef)item(), (__bridge CFDictionaryRef)@{(__bridge id)kSecValueData: data});
    return st;
}

NSDictionary *daisy_steam_profile(BOOL *stored) {
    if (stored) *stored = NO;
    NSMutableDictionary *query = [item() mutableCopy];
    query[(__bridge id)kSecReturnData] = @YES;
    CFTypeRef found = NULL;
    NSDictionary *kept = nil;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)query, &found) == errSecSuccess) {
        kept = checked(CFBridgingRelease(found));
    }
    NSURL *url = [NSBundle.mainBundle URLForResource:@"SteamProfile" withExtension:@"plist"];
    NSDictionary *built = url ? checked([NSData dataWithContentsOfURL:url]) : nil;
    if (!built || [built isEqual:kept]) return kept ?: built;       /* else a later build: another account, or other add-ons */
    if (daisy_steam_keep(built) == errSecSuccess && stored) *stored = YES;
    return built;
}

static NSArray<NSDictionary *> *addons(void) {
    static NSArray *all;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray *good = [NSMutableArray array];
        id list = daisy_steam_profile(NULL)[@"dlc"];
        if ([list isKindOfClass:NSArray.class]) for (id d in list)
            if ([d isKindOfClass:NSDictionary.class] && [d[@"app_id"] isKindOfClass:NSNumber.class] && [d[@"name"] isKindOfClass:NSString.class]) [good addObject:d];
        all = [good copy];
    });
    return all;
}
int pe2_ios_steam_dlc(uint32_t app) {
    for (NSDictionary *d in addons()) if ([d[@"app_id"] unsignedIntValue] == app)
        return ![d[@"owned"] isEqual:@YES] ? 0 : [d[@"installed"] isEqual:@YES] ? 2 : 1;
    return 0;
}
int pe2_ios_steam_dlc_at(int i, uint32_t *app, const char **name) {
    NSArray *all = addons();
    if (i < 0 || (NSUInteger)i >= all.count) return 0;
    *app = [all[(NSUInteger)i][@"app_id"] unsignedIntValue];
    *name = [all[(NSUInteger)i][@"name"] UTF8String] ?: "";
    return 1;
}

uint32_t pe2_ios_steam_depot(int i) {
    static NSArray *all;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ all = daisy_steam_profile(NULL)[@"depots"]; });
    if (![all isKindOfClass:NSArray.class] || i < 0 || (NSUInteger)i >= all.count) return 0;
    return [all[(NSUInteger)i] isKindOfClass:NSNumber.class] ? [all[(NSUInteger)i] unsignedIntValue] : 0;
}
uint32_t pe2_ios_steam_build(void) {
    id n = daisy_steam_profile(NULL)[@"build"];
    return [n isKindOfClass:NSNumber.class] ? [n unsignedIntValue] : 0;
}

uint64_t pe2_ios_steam_id(void) {
    static uint64_t steamID;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (!pe2_ios_steam_appid) return;
        BOOL stored;
        NSDictionary *profile = daisy_steam_profile(&stored);
        if (profile) steamID = [profile[@"high"] unsignedLongLongValue] << 32 | [profile[@"low"] unsignedLongLongValue];
        fprintf(stderr, "steam: %s\n", !steamID ? "this app has no Steam profile for the game" :
                stored ? "the profile from the Mac's Steam is kept in the Keychain" : "offline, with the owner's profile");
    });
    return steamID;
}
