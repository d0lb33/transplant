/* What every connection of ios/Nearby.h is made of: messages, the key that two devices make together, and TLS with it. */
#pragma once
#import <CommonCrypto/CommonCrypto.h>
#import <Foundation/Foundation.h>
#include <ifaddrs.h>
#include <netinet/in.h>
#import <Network/Network.h>
#import <Security/Security.h>
#include <arpa/inet.h>
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunused-function"

enum { LONGEST = 256 << 10, CHUNK = 1 << 20, KEY = 32 };
typedef void (^Got)(NSDictionary *message);                 /* nil: the connection is over */

// ---------------------------------------------------------------- messages

static inline void sendMessage(nw_connection_t c, NSDictionary *message, dispatch_block_t then) {
    NSData *j = [NSJSONSerialization dataWithJSONObject:message options:0 error:nil];
    uint32_t n = htonl((uint32_t)j.length);
    NSMutableData *d = [NSMutableData dataWithBytes:&n length:4];
    [d appendData:j];
    dispatch_data_t out = dispatch_data_create(d.bytes, d.length, NULL, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
    nw_connection_send(c, out, NW_CONNECTION_DEFAULT_MESSAGE_CONTEXT, true, ^(nw_error_t e) { (void)e; if (then) then(); });
}
static inline void sendLast(nw_connection_t c, NSDictionary *message) { sendMessage(c, message, ^{ nw_connection_cancel(c); }); }
static inline NSData *flat(dispatch_data_t d) {
    NSMutableData *all = [NSMutableData data];
    if (d) dispatch_data_apply(d, ^bool(dispatch_data_t r, size_t at, const void *p, size_t n) { (void)r; (void)at; [all appendBytes:p length:n]; return true; });
    return all;
}
static inline void message(nw_connection_t c, Got got) {
    nw_connection_receive(c, 4, 4, ^(dispatch_data_t d, nw_content_context_t x, bool end, nw_error_t e) {
        (void)x; (void)end;
        if (e || !d || dispatch_data_get_size(d) != 4) { got(nil); return; }
        uint32_t n;
        [flat(d) getBytes:&n length:4];
        n = ntohl(n);
        if (!n || n > LONGEST) { got(nil); return; }
        nw_connection_receive(c, n, n, ^(dispatch_data_t body, nw_content_context_t x2, bool end2, nw_error_t e2) {
            (void)x2; (void)end2;
            id m = !e2 && body && dispatch_data_get_size(body) == n ? [NSJSONSerialization JSONObjectWithData:flat(body) options:0 error:nil] : nil;
            got([m isKindOfClass:NSDictionary.class] ? m : nil);
        });
    });
}
static inline NSString *text(NSDictionary *m, NSString *key, NSUInteger longest) {
    NSString *s = [m[key] isKindOfClass:NSString.class] ? m[key] : nil;
    if (!s.length || s.length > longest || [s rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].length) return nil;
    return s;
}
static inline NSData *bytes(NSDictionary *m, NSString *key, NSUInteger size) {
    NSString *s = text(m, key, MAX(400u, size * 2));
    NSData *d = s ? [[NSData alloc] initWithBase64EncodedString:s options:0] : nil;
    return d.length == size ? d : nil;
}
static inline NSString *base64(NSData *d) { return [d base64EncodedStringWithOptions:0]; }

// ---------------------------------------------------------------- the key both make

static inline NSData *sha(NSArray<NSData *> *parts) {
    CC_SHA256_CTX x;
    CC_SHA256_Init(&x);
    for (NSData *p in parts) {                              // each with its length, so no two lists look the same
        uint32_t n = htonl((uint32_t)p.length);
        CC_SHA256_Update(&x, &n, 4);
        CC_SHA256_Update(&x, p.bytes, (CC_LONG)p.length);
    }
    NSMutableData *d = [NSMutableData dataWithLength:32];
    CC_SHA256_Final(d.mutableBytes, &x);
    return d;
}
static inline NSData *mac(NSData *key, NSData *d) {
    NSMutableData *out = [NSMutableData dataWithLength:32];
    CCHmac(kCCHmacAlgSHA256, key.bytes, key.length, d.bytes, d.length, out.mutableBytes);
    return out;
}
static inline NSData *utf(NSString *s) { return [s dataUsingEncoding:NSUTF8StringEncoding]; }
static inline BOOL same(NSData *a, NSData *b) { return a.length == b.length && a.length && !timingsafe_bcmp(a.bytes, b.bytes, a.length); }
static inline NSData *randomBytes(size_t n) {
    NSMutableData *d = [NSMutableData dataWithLength:n];
    return SecRandomCopyBytes(kSecRandomDefault, n, d.mutableBytes) ? nil : d;
}
static inline NSDictionary *curve(void) {
    static NSDictionary *d;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ d = @{(__bridge id)kSecAttrKeyType: (__bridge id)kSecAttrKeyTypeECSECPrimeRandom, (__bridge id)kSecAttrKeySizeInBits: @256}; });
    return d;
}
static inline NSData *agree(SecKeyRef mine, NSData *theirs) {
    NSMutableDictionary *kind = [curve() mutableCopy];
    kind[(__bridge id)kSecAttrKeyClass] = (__bridge id)kSecAttrKeyClassPublic;
    SecKeyRef other = SecKeyCreateWithData((__bridge CFDataRef)theirs, (__bridge CFDictionaryRef)kind, NULL);
    if (!other) return nil;                                 // not a point of the curve
    NSData *d = CFBridgingRelease(SecKeyCopyKeyExchangeResult(mine, kSecKeyAlgorithmECDHKeyExchangeStandard, other, (__bridge CFDictionaryRef)@{}, NULL));
    CFRelease(other);
    return d;
}

// ---------------------------------------------------------------- how two connect

/* keys: {id, name, key} of those that may come in, nil for the plain connection of a pairing. as: this side's own ID when it is the
 * one that connects, with one key; the other side finds the key by it. */
static inline nw_parameters_t parameters(NSArray<NSDictionary *> *keys, NSString *as) {
    nw_parameters_configure_protocol_block_t tcp = ^(nw_protocol_options_t o) {
        nw_tcp_options_set_enable_keepalive(o, true);       // one that is gone does not keep its place
        nw_tcp_options_set_keepalive_idle_time(o, 10);
        nw_tcp_options_set_keepalive_interval(o, 5);
        nw_tcp_options_set_keepalive_count(o, 4);
        if (as) nw_tcp_options_set_connection_timeout(o, 15);
    };
    nw_parameters_configure_protocol_block_t tls = !keys ? NW_PARAMETERS_DISABLE_PROTOCOL : ^(nw_protocol_options_t o) {
        sec_protocol_options_t s = nw_tls_copy_sec_protocol_options(o);
        for (NSDictionary *m in keys) {
            NSData *k = m[@"key"], *i = utf(as ?: m[@"id"]);
            sec_protocol_options_add_pre_shared_key(s, dispatch_data_create(k.bytes, k.length, NULL, DISPATCH_DATA_DESTRUCTOR_DEFAULT),
                dispatch_data_create(i.bytes, i.length, NULL, DISPATCH_DATA_DESTRUCTOR_DEFAULT));
        }
        sec_protocol_options_append_tls_ciphersuite(s, (tls_ciphersuite_t)TLS_PSK_WITH_AES_128_GCM_SHA256);
        sec_protocol_options_set_min_tls_protocol_version(s, tls_protocol_version_TLSv12);
    };
    nw_parameters_t p = nw_parameters_create_secure_tcp(tls, tcp);
    nw_parameters_set_include_peer_to_peer(p, true);        // straight to each other where there is no network
    return p;
}
/* A cable, or the network that this device shares, has an address. On iOS en0 is Wi-Fi. */
static inline bool wired(void) {
    struct ifaddrs *all = NULL;
    bool yes = false;
    if (getifaddrs(&all)) return true;
    for (struct ifaddrs *i = all; i && !yes; i = i->ifa_next) {
        if (!i->ifa_addr || i->ifa_addr->sa_family != AF_INET || !strcmp(i->ifa_name, "en0") || (strncmp(i->ifa_name, "en", 2) && strncmp(i->ifa_name, "bridge", 6))) continue;
        yes = ntohl(((struct sockaddr_in *)(void *)i->ifa_addr)->sin_addr.s_addr) >> 16 != 0xa9fe;      // 169.254: nobody answered there
    }
    freeifaddrs(all);
    return yes;
}
/* A listener sets up some 75 MB of addresses for every network interface of the device, and keeps them after it is closed. An iPhone has
   many for cellular data, VPNs and cables, where no other device is found: 1,404 MB in all, of the few GB that an app and its game have. */
static inline void here_only(nw_parameters_t p) {
    nw_parameters_prohibit_interface_type(p, nw_interface_type_cellular);
    nw_parameters_prohibit_interface_type(p, nw_interface_type_other);
    if (!wired()) nw_parameters_prohibit_interface_type(p, nw_interface_type_wired);
}
#pragma clang diagnostic pop
