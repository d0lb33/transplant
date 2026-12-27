/* What a program keeps in Windows' Credential Manager (CredWrite and its family), such as the tokens of a sign-in: Halo keeps
   those of an Xbox account there, and asks the servers again and again when it cannot. Each is an item of its own in the
   device's Keychain, for this device only, and belongs to the game that made it. It is never in a game's folder, so it is
   in no backup or shared save. An app that is signed without a Keychain group has none, as a test build on a Mac: its
   items are in a file beside the game's folder that only this user can read, as for paired devices (ios/Nearby.m), and
   the log says so once. Nothing here writes a name or a value to the log. */
#include "w64.h"
#ifndef DAISY_W32
#include <TargetConditionals.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#import <Foundation/Foundation.h>
#import <Security/Security.h>
typedef uint16_t u16;
extern const w64_mod *w64_main;
typedef struct { u16 *word; uint32_t flags, size; uint8_t *value; } attr;
typedef struct { uint32_t flags, type; u16 *target, *comment; uint64_t written; uint32_t size; uint8_t *blob; uint32_t persist, attrs; attr *attr; u16 *alias, *user; } cred;
_Static_assert(sizeof(cred) == 80 && sizeof(attr) == 24, "CREDENTIALW");
enum { NOT_FOUND = 1168, BAD_PARAM = 87, BAD_FLAGS = 1004, TOO_LONG = 1783, MOST = 5 * 512 };
static int no(uint32_t e) { *(uint32_t *)(w64_teb() + 0x68) = e; return 0; }

static pthread_mutex_t g_m = PTHREAD_MUTEX_INITIALIZER;
static NSMutableDictionary *g_all;      /* every item of this game, by its key; NSDictionary values */
static NSString *text(const u16 *s) { if (!s) return nil; size_t n = 0; while (s[n]) n++; return [NSString stringWithCharacters:s length:n]; }
static NSString *key(uint32_t type, NSString *target) { return [NSString stringWithFormat:@"%u:%@", type, target.lowercaseString]; }   /* a target has no case */

/* ---- where they are kept */
static NSString *owner(void) { return [@"Transplant sign-ins of " stringByAppendingString:[@(w64_main ? w64_main->name : "app.exe") lowercaseString]]; }
static NSString *file(void) {   /* without a Keychain. nil: nowhere */
    if (getenv("W64_CRED_FILE")) return @(getenv("W64_CRED_FILE"));
#if TARGET_OS_IOS
    NSString *d = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject; [NSFileManager.defaultManager createDirectoryAtPath:d withIntermediateDirectories:YES attributes:nil error:nil];
    return [d stringByAppendingPathComponent:[owner() stringByAppendingPathExtension:@"plist"]];
#else
    return nil;
#endif
}
static NSData *packed(id o) { return [NSPropertyListSerialization dataWithPropertyList:o format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil]; }
static NSDictionary *unpacked(NSData *d) { id o = d ? [NSPropertyListSerialization propertyListWithData:d options:0 format:0 error:nil] : nil; return [o isKindOfClass:NSDictionary.class] ? o : nil; }
static BOOL in_file(NSString *k, NSDictionary *item) {   /* item nil: take it out */
    NSString *p = file(); if (!p) return NO; NSMutableDictionary *all = [NSMutableDictionary dictionaryWithDictionary:unpacked([NSData dataWithContentsOfFile:p]) ?: @{}];
    if (!item && !all[k]) return YES; if (item) all[k] = item; else [all removeObjectForKey:k];
    NSString *t = [p stringByAppendingString:@".new"]; [NSFileManager.defaultManager removeItemAtPath:t error:nil];   /* never readable by others, not even while it is written */
    NSMutableDictionary *how = [NSMutableDictionary dictionaryWithObject:@0600 forKey:NSFilePosixPermissions];
#if TARGET_OS_IOS
    how[NSFileProtectionKey] = NSFileProtectionCompleteUntilFirstUserAuthentication;
#endif
    if (![NSFileManager.defaultManager createFileAtPath:t contents:packed(all) attributes:how] || rename(t.fileSystemRepresentation, p.fileSystemRepresentation)) return NO;
    [[NSURL fileURLWithPath:p] setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil]; return YES; }
#if TARGET_OS_IOS
static NSMutableDictionary *place(NSString *k) {
    NSMutableDictionary *q = [NSMutableDictionary dictionaryWithObjectsAndKeys:(id)kSecClassGenericPassword, (id)kSecClass, owner(), (id)kSecAttrService, nil]; if (k) q[(id)kSecAttrAccount] = k; return q; }
#endif
static BOOL keep(NSString *k, NSDictionary *item) {
#if TARGET_OS_IOS
    NSDictionary *q = place(k); OSStatus e;
    if (!item) { e = SecItemDelete((CFDictionaryRef)q); return in_file(k, nil) && (!e || e == errSecItemNotFound || e == errSecMissingEntitlement); }
    e = SecItemUpdate((CFDictionaryRef)q, (CFDictionaryRef)@{(id)kSecValueData: packed(item)});
    if (e == errSecItemNotFound) { NSMutableDictionary *a = place(k); a[(id)kSecValueData] = packed(item); a[(id)kSecAttrAccessible] = (id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly; e = SecItemAdd((CFDictionaryRef)a, 0); }
    if (!e) { in_file(k, nil); return YES; }
    BOOL ok = in_file(k, item); static int said; if (!said++) fprintf(stderr, "sign-ins: this app has no Keychain (%d); they are %s\n", (int)e, ok ? "in a file of its own" : "kept until the game ends"); return ok;
#else
    return in_file(k, item);
#endif
}
static NSMutableDictionary *all(void) {   /* under g_m */
    if (g_all) return g_all; g_all = [NSMutableDictionary new]; NSString *p = file(); NSDictionary *f = p ? unpacked([NSData dataWithContentsOfFile:p]) : nil;
    for (NSString *k in f) if ([f[k] isKindOfClass:NSDictionary.class]) g_all[k] = f[k];
#if TARGET_OS_IOS
    NSMutableDictionary *q = place(nil); q[(id)kSecMatchLimit] = (id)kSecMatchLimitAll; q[(id)kSecReturnAttributes] = @YES; CFTypeRef found = 0;
    if (!SecItemCopyMatching((CFDictionaryRef)q, &found)) { for (NSDictionary *a in (NSArray *)found) {   /* the data of all at once is not given everywhere */
            NSString *k = a[(id)kSecAttrAccount]; NSMutableDictionary *one = place(k); one[(id)kSecReturnData] = @YES; CFTypeRef d = 0;
            if (!SecItemCopyMatching((CFDictionaryRef)one, &d)) { NSDictionary *i = unpacked((NSData *)d); if (i) g_all[k] = i; CFRelease(d); } } CFRelease(found); }
#endif
    return g_all; }

/* ---- CREDENTIALW <-> an item */
static NSDictionary *item_of(const cred *c, NSData *blob) {
    NSMutableDictionary *i = [NSMutableDictionary dictionary]; i[@"type"] = @(c->type); i[@"target"] = text(c->target); i[@"persist"] = @(c->persist); i[@"blob"] = blob;
    i[@"written"] = @((uint64_t)((NSDate.date.timeIntervalSince1970 + 11644473600.0) * 1e7)); if (c->comment) i[@"comment"] = text(c->comment); if (c->alias) i[@"alias"] = text(c->alias); if (c->user) i[@"user"] = text(c->user);
    NSMutableArray *a = [NSMutableArray array]; for (uint32_t k = 0; k < c->attrs; k++) [a addObject:@[text(c->attr[k].word) ?: @"", @(c->attr[k].flags), [NSData dataWithBytes:c->attr[k].value length:c->attr[k].size]]]; i[@"attrs"] = a; return i; }
/* A credential and all that it points at are one block, for one CredFree. to 0: only counts. */
static u16 *put(uint8_t **to, size_t *n, NSString *s) { if (!s) return 0; size_t k = (s.length + 1) * 2; u16 *at = *to ? (u16 *)(*to + *n) : 0; if (at) { [s getCharacters:at range:NSMakeRange(0, s.length)]; at[s.length] = 0; } *n += k; return at; }
static uint8_t *put_data(uint8_t **to, size_t *n, NSData *d) { uint8_t *at = *to && d.length ? *to + *n : 0; if (at) memcpy(at, d.bytes, d.length); *n += (d.length + 1) & ~1ul; return at; }
static size_t lay(NSDictionary *i, cred *c, uint8_t *to) {   /* after the credential itself: its attributes, then text and data */
    NSArray *a = i[@"attrs"]; size_t n = a.count * sizeof(attr); cred none; if (!c) c = &none; memset(c, 0, sizeof *c); attr *t = (attr *)to; if (to) memset(to, 0, n);
    c->type = [i[@"type"] unsignedIntValue]; c->persist = [i[@"persist"] unsignedIntValue]; c->written = [i[@"written"] unsignedLongLongValue]; c->target = put(&to, &n, i[@"target"]); c->comment = put(&to, &n, i[@"comment"]);
    c->alias = put(&to, &n, i[@"alias"]); c->user = put(&to, &n, i[@"user"]); c->size = (uint32_t)[i[@"blob"] length]; c->blob = put_data(&to, &n, i[@"blob"]); c->attrs = (uint32_t)a.count; c->attr = a.count ? t : 0;
    for (NSUInteger k = 0; k < a.count; k++) { u16 *w = put(&to, &n, a[k][0]); uint8_t *v = put_data(&to, &n, a[k][2]); if (to) t[k] = (attr){w, [a[k][1] unsignedIntValue], (uint32_t)[a[k][2] length], v}; }
    return (n + 7) & ~7ul; }

/* ---- the functions */
#define CR(n, r, ...) W64(advapi32, n, r, __VA_ARGS__)
CR(CredWriteW, int, const cred *c, uint32_t f) { @autoreleasepool {
    if (!c || !c->target || !*c->target || !c->type || c->type > 7 || !c->persist || c->persist > 3 || c->attrs > 64 || (c->attrs && !c->attr) || (c->size && !c->blob)) return no(BAD_PARAM);
    if (f & ~1u) return no(BAD_FLAGS); if (c->size > MOST) return no(TOO_LONG); for (uint32_t k = 0; k < c->attrs; k++) if (c->attr[k].size > 256 || (c->attr[k].size && !c->attr[k].value)) return no(BAD_PARAM);
    NSString *k = key(c->type, text(c->target)); pthread_mutex_lock(&g_m); NSDictionary *old = all()[k]; int gone = f & 1 && !old;   /* CRED_PRESERVE_CREDENTIAL_BLOB */
    if (!gone) { NSDictionary *i = item_of(c, f & 1 ? old[@"blob"] : [NSData dataWithBytes:c->blob length:c->size]); all()[k] = i; keep(k, c->persist == 1 ? nil : i); }   /* CRED_PERSIST_SESSION is for this run only */
    pthread_mutex_unlock(&g_m); return gone ? no(NOT_FOUND) : 1; } }
CR(CredReadW, int, const u16 *target, uint32_t type, uint32_t f, cred **o) { @autoreleasepool {
    if (!o) return no(BAD_PARAM); *o = 0; if (!target || !*target || !type) return no(BAD_PARAM); if (f) return no(BAD_FLAGS);
    pthread_mutex_lock(&g_m); NSDictionary *i = [[all()[key(type, text(target))] retain] autorelease]; pthread_mutex_unlock(&g_m); if (!i) return no(NOT_FOUND);
    cred *c = malloc(sizeof *c + lay(i, 0, 0)); lay(i, c, (uint8_t *)(c + 1)); *o = c; return 1; } }
CR(CredDeleteW, int, const u16 *target, uint32_t type, uint32_t f) { @autoreleasepool {
    if (!target || !*target || !type) return no(BAD_PARAM); if (f) return no(BAD_FLAGS); NSString *k = key(type, text(target));
    pthread_mutex_lock(&g_m); int had = all()[k] != nil; if (had) { [all() removeObjectForKey:k]; keep(k, nil); } pthread_mutex_unlock(&g_m); return had ? 1 : no(NOT_FOUND); } }
CR(CredEnumerateW, int, const u16 *filter, uint32_t f, uint32_t *n, cred ***o) { @autoreleasepool {
    if (!n || !o) return no(BAD_PARAM); *n = 0; *o = 0; if (f & ~1u || (f & 1 && filter)) return no(BAD_FLAGS); NSString *w = text(filter).lowercaseString; BOOL open = [w hasSuffix:@"*"]; if (open) w = [w substringToIndex:w.length - 1];
    NSMutableArray *fit = [NSMutableArray array]; pthread_mutex_lock(&g_m); NSDictionary *a = all();
    for (NSString *k in [a.allKeys sortedArrayUsingSelector:@selector(compare:)]) { NSString *t = [a[k][@"target"] lowercaseString]; if (!w || (open ? !w.length || [t hasPrefix:w] : [t isEqual:w])) [fit addObject:a[k]]; }
    pthread_mutex_unlock(&g_m); if (!fit.count) return no(NOT_FOUND);
    size_t head = fit.count * 8, size = head; for (NSDictionary *i in fit) size += sizeof(cred) + lay(i, 0, 0); cred **t = malloc(size); uint8_t *at = (uint8_t *)t + head;
    for (NSUInteger k = 0; k < fit.count; k++) { t[k] = (cred *)at; at += sizeof(cred) + lay(fit[k], t[k], at + sizeof(cred)); } *n = (uint32_t)fit.count; *o = t; return 1; } }
CR(CredFree, void, void *p) { free(p); }
#endif
