/* Generalized Steamworks bridge for DAISY iOS / iPadOS.
 *
 * Supports three legitimate ownership-verification modes (parameterized by pe2_ios_steam_appid):
 *  1. Build-time Mac provisioning (`tools/steam_ios_helper.py --provision`): verifies ownership
 *     against the Mac's live Steam client and embeds `SteamProfile.plist`. On first iPad launch,
 *     the profile is persisted into the iOS Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`)
 *     so subsequent launches run fully offline without a Mac.
 *  2. Live TLS-pinned Wi-Fi pairing (`tools/steam_ios_helper.py --wifi`): verifies live sign-in
 *     and ownership over LAN HTTPS with certificate pinning + Bearer token, then saves the offline
 *     profile into Keychain.
 *
 * With neither (no SteamProfile.plist and no WiFiPairing.plist in the app, or the Mac helper unreachable),
 * every Steam call fails at once and pe2_ios_steam_problem() says why, so the host can show it on screen.
 */
#import "daisy_ios.h"
#import "SteamProfile.h"
#import <Security/Security.h>
#include <stdlib.h>
#include <string.h>

/* ---- TLS-pinned LAN HTTPS client (from WiFiPairing.plist) ---- */
@interface DaisySteamWiFi : NSObject <NSURLSessionTaskDelegate>
@property(nonatomic, strong) NSURLSession *session;
@property(nonatomic, strong) NSURL *endpoint;
@property(nonatomic, strong) NSURL *bonjourEndpoint;
@property(nonatomic, strong) NSURL *addressEndpoint;
@property(nonatomic, strong) NSData *certificate;
@property(nonatomic, copy) NSString *token;
+ (instancetype)fromBundle;
- (NSDictionary *)exchange:(NSDictionary *)request;
- (void)close;
@end

@implementation DaisySteamWiFi
+ (instancetype)fromBundle {
    NSURL *url = [NSBundle.mainBundle URLForResource:@"WiFiPairing" withExtension:@"plist"];
    NSDictionary *cfg = url ? [NSDictionary dictionaryWithContentsOfURL:url] : nil;
    if (!cfg) return nil;
    NSString *host = cfg[@"Host"];
    NSURLComponents *ep = [NSURLComponents new];
    ep.scheme = @"https";
    ep.host = host;
    ep.port = cfg[@"Port"];
    ep.path = @"/steam";
    if (!ep.URL || ![host hasSuffix:@".local"]) return nil;

    DaisySteamWiFi *c = [DaisySteamWiFi new];
    c.bonjourEndpoint = c.endpoint = ep.URL;
    NSString *addr = cfg[@"Address"];
    if (addr.length) { ep.host = addr; c.addressEndpoint = ep.URL; }
    c.certificate = cfg[@"Certificate"];
    c.token = cfg[@"Token"];
    NSURLSessionConfiguration *sc = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    sc.timeoutIntervalForRequest = 5;
    sc.timeoutIntervalForResource = 6;
    c.session = [NSURLSession sessionWithConfiguration:sc delegate:c delegateQueue:nil];
    return c;
}

- (void)URLSession:(NSURLSession *)session didReceiveChallenge:(NSURLAuthenticationChallenge *)challenge
 completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))complete {
    SecTrustRef trust = challenge.protectionSpace.serverTrust;
    NSString *host = challenge.protectionSpace.host;
    if (trust && ([host isEqualToString:self.bonjourEndpoint.host] ||
                  [host isEqualToString:self.addressEndpoint.host])) {
        NSArray *chain = CFBridgingRelease(SecTrustCopyCertificateChain(trust));
        SecCertificateRef leaf = (__bridge SecCertificateRef)chain.firstObject;
        if (leaf) {
            NSData *bytes = CFBridgingRelease(SecCertificateCopyData(leaf));
            if ([bytes isEqualToData:self.certificate] &&
                SecTrustSetAnchorCertificates(trust, (__bridge CFArrayRef)@[chain.firstObject]) == errSecSuccess &&
                SecTrustSetAnchorCertificatesOnly(trust, YES) == errSecSuccess &&
                SecTrustEvaluateWithError(trust, NULL)) {
                complete(NSURLSessionAuthChallengeUseCredential, [NSURLCredential credentialForTrust:trust]);
                return;
            }
        }
    }
    complete(NSURLSessionAuthChallengeCancelAuthenticationChallenge, nil);
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
 willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest *))complete {
    complete(nil);
}

- (NSDictionary *)exchange:(NSDictionary *)request at:(NSURL *)endpoint {
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:endpoint];
    req.HTTPMethod = @"POST";
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:request options:0 error:nil];
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [req setValue:[@"Bearer " stringByAppendingString:self.token ?: @""] forHTTPHeaderField:@"Authorization"];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block NSDictionary *reply = nil;
    NSURLSessionDataTask *task = [self.session dataTaskWithRequest:req
                                                 completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        if (!err && [(NSHTTPURLResponse *)resp statusCode] == 200 && data.length && data.length <= 8192) {
            id doc = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([doc isKindOfClass:NSDictionary.class] && [doc[@"session"] isEqual:request[@"session"]] &&
                [doc[@"request"] isEqual:request[@"request"]] && [doc[@"op"] isEqual:request[@"op"]]) {
                reply = doc;
            }
        }
        dispatch_semaphore_signal(done);
    }];
    [task resume];
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 7 * NSEC_PER_SEC))) {
        [task cancel];
        return nil;
    }
    return reply;
}

- (NSDictionary *)exchange:(NSDictionary *)request {
    NSDictionary *reply = [self exchange:request at:self.endpoint];
    if (reply) return reply;
    NSURL *alt = [self.endpoint isEqual:self.bonjourEndpoint] ? self.addressEndpoint : self.bonjourEndpoint;
    if (!alt) return nil;
    reply = [self exchange:request at:alt];
    if (reply) self.endpoint = alt;
    return reply;
}

- (void)close {
    [self.session invalidateAndCancel];
    self.session = nil;
}
@end

/* ---- Steam session state & Keychain persistence ---- */
static uint32_t g_generation, g_warning_hook;
static void resetProxyCache(void);
static uint32_t g_client_obj, g_user_obj, g_apps_obj, g_input_obj, g_utils_obj, g_generic_obj;
static int32_t  g_user_handle, g_pipe_handle;
static NSString *g_session_id;
static DaisySteamWiFi *g_wifi;
static BOOL g_wifi_connected, g_live_signin, g_saved_offline;
static NSDictionary *g_offline_profile;
static NSString *g_steam_problem;

NSString *pe2_ios_steam_problem(void) { return g_steam_problem; }

static void steamUnavailable(NSString *why) {
    if (g_steam_problem) return;
    g_steam_problem = why;
    pe2_ios_report_status(why);
}

static uint32_t currentAppID(void) { return pe2_ios_steam_appid; }

static NSDictionary *offlineReply(NSString *op) {
    if ([op isEqualToString:@"restart"]) return @{@"restart": @NO};
    if ([op isEqualToString:@"init"]) return @{@"initialized": @YES, @"app_id": @(currentAppID())};
    if ([op isEqualToString:@"client"]) return @{@"available": @YES};
    if ([op isEqualToString:@"hook-on"]) return @{@"registered": @YES};
    if ([op isEqualToString:@"hook-off"]) return @{@"registered": @NO};
    if ([op isEqualToString:@"user-handle"]) return @{@"handle": @1};
    if ([op isEqualToString:@"user"] || [op isEqualToString:@"apps"] || [op isEqualToString:@"input"])
        return @{@"available": @YES, @"handle": @1};
    if ([op isEqualToString:@"logged-on"]) return @{@"logged_on": @YES};
    if ([op isEqualToString:@"launch-command"]) return @{@"count": @0, @"data": @""};
    if ([op isEqualToString:@"steam-id"]) return g_offline_profile;
    return @{};
}

void pe2_ios_steam_begin(void) {
    resetProxyCache();
    g_warning_hook = g_client_obj = g_user_obj = g_apps_obj = g_input_obj = g_utils_obj = g_generic_obj = 0;
    g_user_handle = g_pipe_handle = 0;
    g_generation = 0;
    g_session_id = NSUUID.UUID.UUIDString.lowercaseString;
    [g_wifi close];
    g_wifi = nil;
    g_wifi_connected = g_live_signin = g_saved_offline = NO;
    g_offline_profile = nil;
    g_steam_problem = nil;

    if (!currentAppID()) return;

    g_offline_profile = daisy_steam_profile(&g_saved_offline);
    if (g_saved_offline) pe2_ios_report_status(@"Stored verified Mac Steam profile in Keychain for offline play.");
    if (g_offline_profile) {
        pe2_ios_report_status(@"Starting with verified offline Steam profile (Keychain).");
        return;
    }

    g_wifi = [DaisySteamWiFi fromBundle];
    if (!g_wifi) {
        steamUnavailable(@"This build has no Steam profile, so Steam calls will fail.\n"
                         @"Rebuild with --provision-steam (Steam signed in on your Mac) or --prepare-wifi.");
    }
}

static NSDictionary *makeRequest(NSString *op) {
    return @{
        @"session": g_session_id ?: @"",
        @"request": NSUUID.UUID.UUIDString.lowercaseString,
        @"op": op,
        @"app_id": @(currentAppID()),
        @"expires": @([NSDate dateWithTimeIntervalSinceNow:180].timeIntervalSince1970),
    };
}

static void deliverWarnings(NSArray *warnings) {
    if (!g_warning_hook || ![warnings isKindOfClass:NSArray.class]) return;
    for (id item in warnings) {
        if (![item isKindOfClass:NSArray.class] || [item count] != 2 ||
            ![item[0] isKindOfClass:NSNumber.class] || ![item[1] isKindOfClass:NSString.class]) continue;
        NSData *data = [[NSData alloc] initWithBase64EncodedString:item[1] options:0];
        if (!data || data.length > 480) continue;
        char *msg = lo_alloc((uint32_t)data.length + 1, 1);
        if (!msg) break;
        [data getBytes:msg length:data.length];
        uint32_t args[2] = {[item[0] unsignedIntValue], A32(msg)};
        pe2_callback(g_warning_hook, args, 2);
        lo_free(msg);
    }
}

/* One round trip to the Mac helper, or the offline profile's answer. nil means Steam is unavailable:
   the caller reports failure to the program at once rather than waiting. */
static NSDictionary *steamExchange(NSString *op) {
    if (g_offline_profile) return offlineReply(op);
    if (!g_wifi) return nil;
    if (!g_wifi_connected) pe2_ios_report_status(@"Connecting to Mac Steam helper over Wi-Fi…");
    NSDictionary *req = makeRequest(op);
    NSDictionary *doc = [g_wifi exchange:req] ?: [g_wifi exchange:req];
    if (doc) {
        if (!g_wifi_connected) pe2_ios_report_status(@"Connected to Mac Steam helper over Wi-Fi.");
        g_wifi_connected = YES;
        if ([doc[@"error"] isKindOfClass:NSString.class]) { pe2_ios_report_status(doc[@"error"]); return nil; }
        deliverWarnings(doc[@"warnings"]);
        return doc;
    }
    BOOL wasConnected = g_wifi_connected;
    [g_wifi close];
    g_wifi = nil;
    g_wifi_connected = NO;
    steamUnavailable(wasConnected
        ? @"Lost the Wi-Fi connection to the Mac Steam helper."
        : @"Could not reach the Mac Steam helper over Wi-Fi.\n"
          @"Run tools/steam_ios_helper.py --wifi on your Mac (same network), then relaunch.");
    return nil;
}

void pe2_ios_steam_finish(void) {
    if (g_wifi_connected) [g_wifi exchange:makeRequest(@"finished")];
    [g_wifi close];
    g_wifi = nil;
    g_wifi_connected = NO;
    g_offline_profile = nil;
}

/* ---- Guest COM/vtable proxy builders ---- */
#if __has_include("../w64/steam_widths.h")
#include "../w64/steam_widths.h"
#endif
NATIVE(daisy_steam, Nop0, 0) { return 0; }
NATIVE(daisy_steam, True0, 0) { return 1; }

static uint32_t buildProxy(unsigned slots) {
    uint32_t *obj = lo_alloc((slots + 1) * sizeof(uint32_t), 1);
    if (!obj) return 0;
    obj[0] = A32(obj + 1);
    uint32_t nop = pe2_native_addr("daisy_steam.dll", "Nop0");
    for (unsigned i = 0; i < slots; ++i) obj[1 + i] = nop;
    return A32(obj);
}
static void setProxySlot(uint32_t objAddr, unsigned slot, const char *method) {
    if (!objAddr) return;
    uint32_t *vtable = P(*(uint32_t *)P(objAddr));
    vtable[slot] = pe2_native_addr("daisy_steam.dll", method);
}

/* ---- Steamworks C API exports (steam_api.dll) ---- */
CDECL(steam_api, SteamAPI_RestartAppIfNecessary) {
    if (!currentAppID()) return 0;
    if (a[0] && a[0] != currentAppID()) return 0;
    NSDictionary *doc = steamExchange(@"restart");
    return [doc[@"restart"] boolValue] ? 1 : 0;
}
CDECL(steam_api, SteamAPI_Init) {
    if (!currentAppID()) { g_generation = 1; return 1; }
    NSDictionary *doc = steamExchange(@"init");
    if (![doc[@"initialized"] isEqual:@YES]) return 0;
    g_generation = 1;
    g_user_handle = 1;
    g_pipe_handle = 1;
    return 1;
}
CDECL(steam_api, SteamAPI_InitFlat) {
    if (a[0]) ((char *)P(a[0]))[0] = 0;
    return n_steam_api_SteamAPI_Init(a) ? 0 : 1; /* k_ESteamAPIInitResult_OK = 0 */
}
CDECL(steam_api, SteamAPI_InitSafe) { return n_steam_api_SteamAPI_Init(a); }
CDECL(steam_api, SteamAPI_Shutdown) { g_generation = 0; return 0; }
CDECL(steam_api, SteamAPI_RunCallbacks) { return 0; }
CDECL(steam_api, SteamAPI_IsSteamRunning) { return g_generation ? 1 : 0; }
CDECL(steam_api, SteamAPI_RegisterCallback) { return 0; }
CDECL(steam_api, SteamAPI_UnregisterCallback) { return 0; }
CDECL(steam_api, SteamAPI_RegisterCallResult) { return 0; }
CDECL(steam_api, SteamAPI_UnregisterCallResult) { return 0; }

CDECL(steam_api, SteamAPI_GetHSteamUser) {
    if (!g_generation) return 0;
    NSDictionary *doc = steamExchange(@"user-handle");
    NSNumber *h = doc[@"handle"];
    g_user_handle = h ? h.intValue : 1;
    return (uint32_t)g_user_handle;
}
CDECL(steam_api, SteamAPI_GetHSteamPipe) {
    if (!g_generation) return 0;
    g_pipe_handle = 1;
    return (uint32_t)g_pipe_handle;
}

CDECL(steam_api, SteamInternal_ContextInit) {
    if (!g_generation || pe2_ios_image_bytes(a[0]) < 12) return 0;
    uint32_t *desc = P(a[0]);
    uint32_t ctx = a[0] + 8;
    if (desc[1] != g_generation) {
        if (desc[0] && pe2_is_program_code(desc[0])) pe2_callback(desc[0], &ctx, 1);
        desc[1] = g_generation;
    }
    return ctx;
}

static const char *readInterfaceVersion(uint32_t addr) {
    size_t maxLen = MIN(96u, pe2_ios_image_bytes(addr));
    if (!maxLen) maxLen = 96u;
    const char *s = addr ? P(addr) : NULL;
    if (!s || !memchr(s, 0, maxLen)) return "";
    return s;
}

/* ---- Interface method implementations ---- */
NATIVE(daisy_steam, SetWarningMessageHook, 1) {
    uint32_t cb = a[0];
    if (cb && !pe2_is_program_code(cb)) return 0;
    g_warning_hook = cb;
    steamExchange(cb ? @"hook-on" : @"hook-off");
    return 0;
}
NATIVE(daisy_steam, BLoggedOn, 0) {
    NSDictionary *doc = steamExchange(@"logged-on");
    BOOL on = [doc[@"logged_on"] boolValue];
    if (!g_offline_profile) g_live_signin = on;
    return on ? 1 : 0;
}
NATIVE(daisy_steam, GetSteamID, 1) {
    uint32_t dest = a[0];
    if (!dest) return 0;
    NSDictionary *doc = steamExchange(@"steam-id");
    uint32_t words[2] = {[doc[@"low"] unsignedIntValue], [doc[@"high"] unsignedIntValue]};
    memcpy(P(dest), words, sizeof(words));
    if (g_wifi_connected && g_live_signin && !g_saved_offline && words[1] &&
        [doc[@"owned"] isEqual:@YES] && [doc[@"app_id"] isEqual:@(currentAppID())]) {
        g_saved_offline = (daisy_steam_keep(doc) == errSecSuccess);
        if (g_saved_offline) pe2_ios_report_status(@"Saved verified offline Steam profile to Keychain.");
    }
    return dest;
}
/* GetAuthSessionTicket without a Steam client: no ticket, and a length of 0, as Steam answers when it has none. A game
   sends the length on without a look at the result, so one left as it was made Left 4 Dead 2's own server refuse the
   player ("Invalid Steam key length"). A server that asks Steam about its players still refuses them. */
static uint64_t noTicket(uint32_t *a) { if (a[2]) *(uint32_t *)P(a[2]) = 0; return 0; }     /* k_HAuthTicketInvalid */
NATIVE(daisy_steam, NoSessionTicket3, 3) { return noTicket(a); }      /* buffer, its size, length */
NATIVE(daisy_steam, NoSessionTicket4, 4) { return noTicket(a); }      /* and the identity of the server, from SteamUser022 */
NATIVE(daisy_steam, GetLaunchCommandLine, 2) {
    uint32_t dest = a[0], size = a[1];
    if (!dest || !size) return 0;
    NSDictionary *doc = steamExchange(@"launch-command");
    NSString *encoded = [doc[@"data"] isKindOfClass:NSString.class] ? doc[@"data"] : @"";
    NSData *bytes = [[NSData alloc] initWithBase64EncodedString:encoded options:0];
    size_t copyLen = bytes ? MIN(bytes.length, (size_t)size - 1) : 0;
    if (copyLen) [bytes getBytes:P(dest) length:copyLen];
    ((char *)P(dest))[copyLen] = 0;
    return [doc[@"count"] unsignedIntValue];
}
NATIVE(daisy_steam, BIsSubscribed, 0) { return g_offline_profile || g_live_signin ? 1 : 0; }
NATIVE(daisy_steam, BIsSubscribedApp, 1) { return ((a[0] == currentAppID() || pe2_ios_steam_dlc(a[0])) && (g_offline_profile || g_live_signin)) ? 1 : 0; }
NATIVE(daisy_steam, BIsDlcInstalled, 1) { return (g_offline_profile || g_live_signin) && pe2_ios_steam_dlc(a[0]) == 2; }
NATIVE(daisy_steam, GetDLCCount, 0) { uint32_t app, n = 0; const char *name; while (pe2_ios_steam_dlc_at((int)n, &app, &name)) n++; return n; }
NATIVE(daisy_steam, BIsAppInstalled, 1) { return (g_offline_profile || g_live_signin) && (a[0] == currentAppID() || pe2_ios_steam_dlc(a[0]) == 2); }
NATIVE(daisy_steam, GetInstalledDepots, 3) {       /* App ID, a list and its room */
    uint32_t n = 0, depot;
    if (a[0] == currentAppID() && a[1]) while (n < a[2] && (depot = pe2_ios_steam_depot((int)n))) ((uint32_t *)P(a[1]))[n++] = depot;
    return n;
}
NATIVE(daisy_steam, BGetDLCDataByIndex, 5) {       /* index, App ID, whether the store has it, name and its room */
    uint32_t app; const char *name;
    if (!pe2_ios_steam_dlc_at((int)a[0], &app, &name)) return 0;
    if (a[1]) *(uint32_t *)P(a[1]) = app;
    if (a[2]) *(uint8_t *)P(a[2]) = 1;
    if (a[3] && (int32_t)a[4] > 0) strlcpy((char *)P(a[3]), name, a[4]);
    return 1;
}
NATIVE(daisy_steam, GetCurrentGameLanguage, 0) {
    static char *lang;
    if (!lang) lang = lo_strdup("english");
    return A32(lang);
}
NATIVE(daisy_steam, InputInit, 1) {
    if (g_offline_profile) return pe2_ios_window_container() != nil ? 1 : 0;
    NSDictionary *doc = steamExchange((a[0] & 0xff) ? @"input-init-manual" : @"input-init-auto");
    return [doc[@"initialized"] boolValue] ? 1 : 0;
}
NATIVE(daisy_steam, GetAppID, 0) { return currentAppID(); }

static uint32_t getClientInterface(void) {
    if (!g_client_obj) {
        steamExchange(@"client");
        g_client_obj = buildProxy(48);
        setProxySlot(g_client_obj, 22, "SetWarningMessageHook");
    }
    return g_client_obj;
}
static uint32_t getUserInterface(void) {
    if (!g_user_obj) {
        steamExchange(@"user");
        g_user_obj = buildProxy(40);
        setProxySlot(g_user_obj, 1, "BLoggedOn");
        setProxySlot(g_user_obj, 2, "GetSteamID");
    }
    return g_user_obj;
}
static uint32_t getAppsInterface(void) {
    if (!g_apps_obj) {
        steamExchange(@"apps");
        g_apps_obj = buildProxy(40);
        setProxySlot(g_apps_obj, 0, "BIsSubscribed");
        setProxySlot(g_apps_obj, 4, "GetCurrentGameLanguage"); // ISteamApps::GetCurrentGameLanguage
        setProxySlot(g_apps_obj, 5, "GetCurrentGameLanguage");
        setProxySlot(g_apps_obj, 6, "BIsSubscribedApp");
        setProxySlot(g_apps_obj, 7, "BIsDlcInstalled");
        setProxySlot(g_apps_obj, 10, "GetDLCCount");
        setProxySlot(g_apps_obj, 11, "BGetDLCDataByIndex");
        setProxySlot(g_apps_obj, 17, "GetInstalledDepots");
        setProxySlot(g_apps_obj, 19, "BIsAppInstalled");
        setProxySlot(g_apps_obj, 26, "GetLaunchCommandLine");
    }
    return g_apps_obj;
}
/* The host routes local controllers through XInput. Steam Input has no
   devices here. SteamInput006 slots 3 and 6 each consume one stack word. */
NATIVE(daisy_steam, InputRunFrame, 1) { return 0; }
NATIVE(daisy_steam, GetConnectedControllers, 1) { return 0; }
static uint32_t getInputInterface(void) {
    if (!g_input_obj) {
        steamExchange(@"input");
        g_input_obj = buildProxy(56);
        setProxySlot(g_input_obj, 0, "InputInit");
        setProxySlot(g_input_obj, 3, "InputRunFrame");
        setProxySlot(g_input_obj, 6, "GetConnectedControllers");
    }
    return g_input_obj;
}
static uint32_t getUtilsInterface(void) {
    if (!g_utils_obj) {
        g_utils_obj = buildProxy(48);
        setProxySlot(g_utils_obj, 9, "GetAppID");
    }
    return g_utils_obj;
}
static uint32_t getGenericInterface(void) {
    if (!g_generic_obj) g_generic_obj = buildProxy(64);
    return g_generic_obj;
}

static uint32_t resolveBase(const char *ver) {
    if (!strncasecmp(ver, "SteamClient", 11)) return getClientInterface();
    if (!strncasecmp(ver, "SteamUserStats", 14)) return getGenericInterface();
    if (!strncasecmp(ver, "SteamUser", 9)) return getUserInterface();
    if (!strncasecmp(ver, "STEAMAPPS_INTERFACE", 19) || !strncasecmp(ver, "SteamApps", 9)) return getAppsInterface();
    if (!strncasecmp(ver, "SteamInput", 10)) return getInputInterface();
    if (!strncasecmp(ver, "SteamUtils", 10)) return getUtilsInterface();
    /* Return a safe no-op interface object for secondary Steamworks interfaces (Friends, RemoteStorage, etc.). */
    return getGenericInterface();
}

static uint32_t emptyPersona;
static void resetProxyCache(void) {
    emptyPersona = 0;
#if __has_include("../w64/steam_widths.h")
    for (size_t i = 0; i < sizeof(shapes)/sizeof(shapes[0]); ++i) shapes[i].obj = 0;
#endif
}
#if __has_include("../w64/steam_widths.h")
// Return a guest string when no persona is available.
static uint32_t absentName(void) {
    if (!emptyPersona) emptyPersona = A32(lo_strdup(""));
    return emptyPersona;
}
NATIVE(daisy_steam, NoLocalName, 0) { return absentName(); }
NATIVE(daisy_steam, NoFriendName, 2) { return absentName(); }
#endif
static uint32_t resolveInterfaceByName(const char *ver) {
    uint32_t obj = resolveBase(ver);
    if (!obj) return 0;
#if __has_include("../w64/steam_widths.h")
    for (unsigned k=0; k<sizeof(shapes)/sizeof(shapes[0]); ++k) {
        struct CallShape *shape = &shapes[k];
        if (strcasecmp(ver,shape->name)) continue;
        if (shape->obj) return shape->obj;
        unsigned count = shape->count;
        // Versions can have different stack layouts. Keep the base proxy
        // immutable and provide a separate vtable for each requested version.
        unsigned slots = obj == g_generic_obj ? 64 : obj == g_input_obj ? 56 :
                         (obj == g_client_obj || obj == g_utils_obj) ? 48 : 40;
        uint32_t base = obj;
        obj = buildProxy(MAX(count,slots));
        if (!obj) return 0;
        uint32_t *vt = P(*(uint32_t *)P(obj));
        memcpy(vt, P(*(uint32_t *)P(base)), slots * sizeof(*vt));
        uint32_t nop = pe2_native_addr("daisy_steam.dll", "Nop0");
        for (unsigned i=0; i<count; ++i)
            if (vt[i] == nop && shape->words[i]) setProxySlot(obj,i,emptyName[shape->words[i]]);
        if (!strncasecmp(ver, "SteamUser0", 10) && atoi(ver + 9) >= 12) {
            unsigned ticket = shape->words[12] ? 12 : 13;        /* SteamUser015 put GetVoiceOptimalSampleRate before it */
            setProxySlot(obj, ticket, shape->words[ticket] == 4 ? "NoSessionTicket4" : "NoSessionTicket3");
        }
        if (!strcmp(ver,"SteamFriends017")) {
            setProxySlot(obj,0,"NoLocalName");
            setProxySlot(obj,7,"NoFriendName");
        }
        return shape->obj = obj;
    }
#endif
    return obj;
}

CDECL(steam_api, SteamInternal_CreateInterface) {
    return resolveInterfaceByName(readInterfaceVersion(a[0]));
}
CDECL(steam_api, SteamInternal_FindOrCreateUserInterface) {
    return resolveInterfaceByName(readInterfaceVersion(a[1]));
}
CDECL(steam_api, SteamInternal_FindOrCreateGameServerInterface) {
    // The client-only bridge has no game server interfaces.
    return 0;
}
CDECL(steam_api, SteamClient) { return getClientInterface(); }
CDECL(steam_api, SteamUser) { return getUserInterface(); }
CDECL(steam_api, SteamApps) { return getAppsInterface(); }
CDECL(steam_api, SteamUtils) { return getUtilsInterface(); }
CDECL(steam_api, SteamInput) { return getInputInterface(); }
CDECL(steam_api, SteamUserStats) { return getGenericInterface(); }
CDECL(steam_api, SteamFriends) { return getGenericInterface(); }
CDECL(steam_api, SteamRemoteStorage) { return getGenericInterface(); }


/* No Windows Steam directory is accessible on the device. */
CDECL(steam_api, SteamAPI_GetSteamInstallPath) { return 0; }

/* The app uses the iOS crash reporter. No Windows Breakpad or callback SEH. */
CDECL(steam_api, SteamAPI_SetTryCatchCallbacks) { return 0; }
CDECL(steam_api, SteamAPI_SetMiniDumpComment) { return 0; }
CDECL(steam_api, SteamAPI_UseBreakpadCrashHandler) { return 0; }
CDECL(steam_api, SteamAPI_WriteMiniDump) { return 0; }

/* A client-only build cannot start a Steam game server. Fail initialization
   and return invalid handles, without touching the Steam client session. */
CDECL(steam_api, SteamInternal_GameServer_Init) { return 0; }
CDECL(steam_api, SteamGameServer_GetHSteamUser) { return 0; }
CDECL(steam_api, SteamGameServer_GetHSteamPipe) { return 0; }
CDECL(steam_api, SteamGameServer_GetIPCCallCount) { return 0; }
CDECL(steam_api, SteamGameServer_RunCallbacks) { return 0; }
CDECL(steam_api, SteamGameServer_Shutdown) { return 0; }
