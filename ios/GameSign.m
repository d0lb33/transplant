/* What iOS wants of a library: a code directory (a SHA-256 of every 4 KB of the file, and the team), and a CMS signature of
 * that directory with the certificates up to Apple's. Apple describes both in TN3126 and in the headers of xnu and Security.
 * The certificates between the player's and Apple's root are read from this app's own signature, which has them. */
#import "GameSign.h"
#import <Security/Security.h>
#include <CommonCrypto/CommonDigest.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <libkern/OSByteOrder.h>
#include <mach-o/loader.h>
#include <sys/stat.h>
#include <unistd.h>
#undef mainBundle        // the app's, not the game's (runtime/game_library.h)

static NSError *fail(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static NSError *fail(NSString *format, ...) {
    va_list ap;
    va_start(ap, format);
    NSString *s = [[NSString alloc] initWithFormat:format arguments:ap];
    va_end(ap);
    return [NSError errorWithDomain:@"TransplantSigning" code:1 userInfo:@{NSLocalizedDescriptionKey: s}];
}
static NSData *sha256(NSData *d) {
    NSMutableData *h = [NSMutableData dataWithLength:32];
    CC_SHA256(d.bytes, (CC_LONG)d.length, h.mutableBytes);
    return h;
}

// ---------------------------------------------------------------- DER, written and read

static NSData *tlv(uint8_t tag, NSData *body) {
    uint8_t h[6] = {tag};
    size_t n = body.length;
    int k = 2;
    if (n < 0x80) h[1] = (uint8_t)n;
    else {
        int bytes = n > 0xffffff ? 4 : n > 0xffff ? 3 : n > 0xff ? 2 : 1;
        h[1] = (uint8_t)(0x80 | bytes);
        for (int i = bytes; i--;) h[k++] = (uint8_t)(n >> 8 * i);
    }
    NSMutableData *d = [NSMutableData dataWithBytes:h length:(NSUInteger)k];
    [d appendData:body];
    return d;
}
static NSData *all(NSArray<NSData *> *parts) {
    NSMutableData *d = [NSMutableData data];
    for (NSData *p in parts) [d appendData:p];
    return d;
}
static NSData *seq(NSArray<NSData *> *parts) { return tlv(0x30, all(parts)); }
#define OID(...) ({ static const uint8_t o_[] = {__VA_ARGS__}; tlv(6, [NSData dataWithBytes:o_ length:sizeof o_]); })
#define OID_SHA256 OID(0x60, 0x86, 0x48, 1, 0x65, 3, 4, 2, 1)
#define OID_DATA OID(0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 7, 1)
#define OID_APPLE_HASHES(n) OID(0x2a, 0x86, 0x48, 0x86, 0xf7, 0x63, 0x64, 9, n)
static NSData *null(void) { return tlv(5, NSData.data); }

typedef struct { uint8_t tag; const uint8_t *start, *body, *end, *next; } item;    /* end: of the body */
/* One element. Apple's own signatures leave some lengths open, ended by two zero bytes. */
static BOOL readItem(const uint8_t *p, const uint8_t *stop, item *it, int depth) {
    if (depth > 24 || stop - p < 2) return NO;
    it->tag = p[0];
    it->start = p;
    uint8_t l = p[1];
    p += 2;
    if (l == 0x80) {
        it->body = p;
        while (stop - p >= 2 && (p[0] || p[1])) {
            item in;
            if (!readItem(p, stop, &in, depth + 1)) return NO;
            p = in.next;
        }
        if (stop - p < 2) return NO;
        it->end = p;
        it->next = p + 2;
        return YES;
    }
    size_t n = l;
    if (l & 0x80) {
        int bytes = l & 0x7f;
        if (bytes > 4 || stop - p < bytes) return NO;
        for (n = 0; bytes--;) n = n << 8 | *p++;
    }
    if ((size_t)(stop - p) < n) return NO;
    it->body = p;
    it->end = it->next = p + n;
    return YES;
}
static BOOL into(const item *of, item *first) { return readItem(of->body, of->end, first, 0); }
static BOOL after(const item *it, const item *in, item *next) { return readItem(it->next, in->end, next, 0); }
static NSData *whole(const item *it) { return [NSData dataWithBytes:it->start length:(NSUInteger)(it->next - it->start)]; }

/* A certificate's issuer and serial number, as they are written in it. */
static BOOL issuerOf(NSData *cert, NSData **issuer, NSData **serial) {
    item c, t, x;
    if (!readItem(cert.bytes, (const uint8_t *)cert.bytes + cert.length, &c, 0) || !into(&c, &t) || !into(&t, &x)) return NO;
    if (x.tag == 0xa0 && !after(&x, &t, &x)) return NO;
    if (x.tag != 2) return NO;
    *serial = whole(&x);
    if (!after(&x, &t, &x) || !after(&x, &t, &x)) return NO;
    *issuer = whole(&x);
    return x.tag == 0x30;
}
static NSData *subjectOf(NSData *cert) {
    item c, t, x;
    if (!readItem(cert.bytes, (const uint8_t *)cert.bytes + cert.length, &c, 0) || !into(&c, &t) || !into(&t, &x)) return nil;
    if (x.tag == 0xa0 && !after(&x, &t, &x)) return nil;
    for (int i = 0; i < 4; i++) if (!after(&x, &t, &x)) return nil;         // algorithm, issuer, validity, subject
    return whole(&x);
}
/* The organizational unit of the subject, which is the team. */
static NSString *teamOf(NSData *cert) {
    NSData *s = subjectOf(cert);
    static const uint8_t ou[] = {6, 3, 0x55, 4, 0x0b};
    NSRange at = s ? [s rangeOfData:[NSData dataWithBytes:ou length:sizeof ou] options:0 range:NSMakeRange(0, s.length)] : NSMakeRange(NSNotFound, 0);
    item v;
    if (at.location == NSNotFound || !readItem((const uint8_t *)s.bytes + NSMaxRange(at), (const uint8_t *)s.bytes + s.length, &v, 0)) return nil;
    return [[NSString alloc] initWithBytes:v.body length:(NSUInteger)(v.end - v.body) encoding:NSUTF8StringEncoding];
}
static NSDate *endOf(NSData *cert) {
    item c, t, x, d;
    if (!readItem(cert.bytes, (const uint8_t *)cert.bytes + cert.length, &c, 0) || !into(&c, &t) || !into(&t, &x)) return nil;
    if (x.tag == 0xa0 && !after(&x, &t, &x)) return nil;
    for (int i = 0; i < 3; i++) if (!after(&x, &t, &x)) return nil;
    if (!into(&x, &d) || !after(&d, &x, &d)) return nil;
    NSString *s = [[NSString alloc] initWithBytes:d.body length:(NSUInteger)(d.end - d.body) encoding:NSASCIIStringEncoding];
    NSDateFormatter *f = [NSDateFormatter new];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    f.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
    f.dateFormat = d.tag == 0x17 ? @"yyMMddHHmmss'Z'" : @"yyyyMMddHHmmss'Z'";
    return [f dateFromString:s];
}

// ---------------------------------------------------------------- this app's own signature

static uint32_t be(const uint8_t *p) { return OSReadBigInt32(p, 0); }

/* A translated game's CodeDirectory has 32 bytes for every 4 KB of code. The library
 * needs the two names, never that array of hashes. Read just the metadata from the
 * same open file, even when the directory is larger than a free range of addresses. */
@interface DaisySignature : NSObject
@property(nonatomic) NSString *identifier, *team;
@property(nonatomic) NSData *entitlements, *cms;
@end
@implementation DaisySignature
@end

static NSString *signatureName(int fd, off_t base, uint32_t size, uint32_t offset) {
    if (!offset || offset >= size) return nil;
    char text[1024];
    size_t n = MIN(sizeof text, size - offset);
    if (pread(fd, text, n, base + offset) != (ssize_t)n || !memchr(text, 0, n)) return nil;
    return [NSString stringWithUTF8String:text];
}

static DaisySignature *signatureAt(int fd, off_t base, uint32_t length) {
    uint8_t head[12];
    struct stat st;
    if (length < sizeof head || fstat(fd, &st) || st.st_size < base + length ||
        pread(fd, head, sizeof head, base) != sizeof head || be(head) != 0xfade0cc0) return nil;
    uint32_t size = be(head + 4), n = be(head + 8);
    if (size < sizeof head || size > length || n > (size - sizeof head) / 8 || n > 1024) return nil;
    DaisySignature *sig = [DaisySignature new];
    for (uint32_t i = 0; i < n; i++) {
        uint8_t entry[8], blob[8];
        if (pread(fd, entry, sizeof entry, base + 12 + 8 * i) != sizeof entry) return nil;
        uint32_t slot = be(entry), off = be(entry + 4);
        if (slot != 0 && slot != 5 && slot != 0x10000) continue;
        off_t at = base + off;
        if (off < 12 + 8 * n || off > size - sizeof blob || pread(fd, blob, sizeof blob, at) != sizeof blob) return nil;
        uint32_t len = be(blob + 4);
        if (len < sizeof blob || len > size - off) return nil;
        if (slot == 0) {
            uint8_t cd[52];
            size_t bytes = MIN(sizeof cd, len);
            if (sig.identifier || bytes < 44 || be(blob) != 0xfade0c02 || pread(fd, cd, bytes, at) != (ssize_t)bytes) return nil;
            sig.identifier = signatureName(fd, at, len, be(cd + 20));
            if (bytes >= 52 && be(cd + 8) >= 0x20200) sig.team = signatureName(fd, at, len, be(cd + 48));
        } else {
            // Only the entitlements and CMS, both small. Never allocate a directory-sized buffer.
            if (len > (1 << 20)) return nil;
            NSMutableData *part = [NSMutableData dataWithLength:len];
            if (pread(fd, part.mutableBytes, len, at) != len) return nil;
            if (slot == 5) sig.entitlements = part;
            else sig.cms = part;
        }
    }
    return sig.identifier ? sig : nil;
}

static DaisySignature *signatureIn(const char *path) {
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return nil;
    struct mach_header_64 h;
    DaisySignature *found = nil;
    if (pread(fd, &h, sizeof h, 0) == sizeof h && h.magic == MH_MAGIC_64 && h.sizeofcmds < 1 << 20) {
        off_t at = sizeof h, end = at + h.sizeofcmds;
        for (uint32_t i = 0; i < h.ncmds && end - at >= 8; i++) {
            struct linkedit_data_command lc;
            if (pread(fd, &lc, 8, at) != 8 || lc.cmdsize < 8 || lc.cmdsize > end - at) break;
            if (lc.cmd == LC_CODE_SIGNATURE && lc.cmdsize >= sizeof lc) {
                if (pread(fd, &lc, sizeof lc, at) == sizeof lc && lc.datasize < 64 << 20)
                    found = signatureAt(fd, lc.dataoff, lc.datasize);
                break;
            }
            at += lc.cmdsize;
        }
    }
    close(fd);
    return found;
}
/* The app ID that a signature's entitlements name, without the team. nil without one, or when it stands for many. */
static NSString *appIdentifierIn(NSData *blob) {
    if (blob.length <= 8) return nil;
    NSDictionary *e = [NSPropertyListSerialization propertyListWithData:[blob subdataWithRange:NSMakeRange(8, blob.length - 8)] options:0 format:NULL error:NULL];
    NSString *full = [e isKindOfClass:NSDictionary.class] ? e[@"application-identifier"] : nil;
    NSRange dot = [full isKindOfClass:NSString.class] ? [full rangeOfString:@"."] : NSMakeRange(NSNotFound, 0);
    if (dot.location == NSNotFound || [full hasSuffix:@"*"] || NSMaxRange(dot) == full.length) return nil;
    return [full substringFromIndex:NSMaxRange(dot)];
}
static NSArray<NSData *> *certificatesIn(DaisySignature *signature) {
    NSData *cms = signature.cms;
    NSMutableArray *out = [NSMutableArray array];
    item info, x, sd;
    const uint8_t *p = cms.bytes;
    if (cms.length <= 8 || !readItem(p + 8, p + cms.length, &info, 0) || !into(&info, &x) || !after(&x, &info, &x) || !into(&x, &sd)) return out;
    if (!into(&sd, &x)) return out;
    while (x.tag != 0xa0) if (!after(&x, &sd, &x)) return out;
    item c;
    for (BOOL ok = into(&x, &c); ok; ok = c.next < x.end && after(&c, &x, &c)) if (c.tag == 0x30) [out addObject:whole(&c)];
    return out;
}
/* This app's program, also when the process is another's (LiveContainer). On a device this code is in the engine (ios/Engine.h), a
 * library beside the program or one that came later. A library's signature has neither the app's ID nor its entitlements. */
static DaisySignature *ownSignature(void) {
    static DaisySignature *own;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Dl_info di = {0};
        if (!dladdr((const void *)daisy_sign_team, &di) || !di.dli_fname) return;
        NSString *program = [@(di.dli_fname).lastPathComponent isEqual:@"engine.dylib"] ? NSBundle.mainBundle.executablePath : nil;
        own = (program ? signatureIn(program.fileSystemRepresentation) : nil) ?: signatureIn(di.dli_fname);
    });
    return own;
}
NSString *daisy_sign_team(void) {
#if TARGET_OS_SIMULATOR         // apps there have no team, so tests/ios/library.sh gives one
    const char *test = getenv("DAISY_TEST_TEAM");
    if (test) return @(test);
#endif
    return ownSignature().team;
}

/* The name a library is signed under. iOS looks for a provisioning profile whose app ID is the team and this name, and a free
 * account's profile is for one app ID: this app's. A game's own name got "non-matching application-identifier" from amfid. */
NSString *daisy_sign_app(void) { return appIdentifierIn(ownSignature().entitlements) ?: ownSignature().identifier; }
static NSString *signingName(NSString *game) { return daisy_sign_team() ? daisy_sign_app() ?: game : game; }

// ---------------------------------------------------------------- the certificate that is kept

static NSData *certificateOf(SecIdentityRef who) {
    SecCertificateRef c = NULL;
    if (!who || SecIdentityCopyCertificate(who, &c) || !c) return nil;
    NSData *d = CFBridgingRelease(SecCertificateCopyData(c));
    CFRelease(c);
    return d;
}
static NSString *const keptKey = @"TransplantCertificate";      // the SHA-256 of the one that is used
static SecIdentityRef copyIdentity(void) {
    NSData *want = [NSUserDefaults.standardUserDefaults dataForKey:keptKey];
    CFTypeRef found = NULL;
    NSDictionary *q = @{(__bridge id)kSecClass: (__bridge id)kSecClassIdentity, (__bridge id)kSecReturnRef: @YES,
                        (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitAll};
    if (!want || SecItemCopyMatching((__bridge CFDictionaryRef)q, &found)) return NULL;
    for (id who in (__bridge_transfer NSArray *)found) {
        NSData *cert = certificateOf((__bridge SecIdentityRef)who);
        if (cert && [sha256(cert) isEqual:want]) return (SecIdentityRef)CFBridgingRetain(who);
    }
    return NULL;
}
static NSData *keptCertificate(void) {
    SecIdentityRef who = copyIdentity();
    NSData *d = certificateOf(who);
    if (who) CFRelease(who);
    return d;
}
NSString *daisy_sign_name(void) {
    NSData *d = keptCertificate();
    SecCertificateRef c = d ? SecCertificateCreateWithData(NULL, (__bridge CFDataRef)d) : NULL;
    NSString *name = c ? CFBridgingRelease(SecCertificateCopySubjectSummary(c)) : nil;
    if (c) CFRelease(c);
    return name;
}
NSDate *daisy_sign_until(void) { NSData *d = keptCertificate(); return d ? endOf(d) : nil; }
void daisy_sign_forget(void) {
    SecIdentityRef who = copyIdentity();
    if (who) { SecItemDelete((__bridge CFDictionaryRef)@{(__bridge id)kSecValueRef: (__bridge id)who}); CFRelease(who); }
    [NSUserDefaults.standardUserDefaults removeObjectForKey:keptKey];
}
static NSData *publicOf(SecKeyRef key) { return key ? CFBridgingRelease(SecKeyCopyExternalRepresentation(key, NULL)) : nil; }
/* What a ContentInfo of plain data holds, or NO for another kind. */
static BOOL plainContent(const item *info, item *data) {
    item x;
    return info->tag == 0x30 && into(info, &x) && [whole(&x) isEqual:OID_DATA] && after(&x, info, &x) && x.tag == 0xa0 &&
        into(&x, &x) && x.tag == 4 && into(&x, data) && data->tag == 0x30;
}
/* The certificate and key of a .p12 that has no password and no checksum. SideStore writes these since CodeSignKit took over
 * from OpenSSL there, whatever password it shows, and SecPKCS12Import refuses them (errSecDecode). */
static NSData *openPlain(NSData *p12, SecKeyRef *key) {
    item pfx, x, safes, info;
    const uint8_t *p = p12.bytes;
    NSMutableArray<NSData *> *certs = [NSMutableArray array];
    SecKeyRef found = NULL;
    if (!p12.length || !readItem(p, p + p12.length, &pfx, 0) || pfx.tag != 0x30 || !into(&pfx, &x) || x.tag != 2 || !after(&x, &pfx, &x) || !plainContent(&x, &safes)) return nil;
    for (BOOL more = into(&safes, &info); more; more = after(&info, &safes, &info)) {
        item bags, bag, kind, v;
        if (!plainContent(&info, &bags)) continue;
        for (BOOL next = into(&bags, &bag); next; next = after(&bag, &bags, &bag)) {
            if (bag.tag != 0x30 || !into(&bag, &kind) || !after(&kind, &bag, &v) || v.tag != 0xa0 || !into(&v, &v) || v.tag != 0x30) continue;
            NSData *type = whole(&kind);
            item y;
            if ([type isEqual:OID(0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 12, 10, 1, 3)]) {
                if (into(&v, &y) && after(&y, &v, &y) && y.tag == 0xa0 && into(&y, &y) && y.tag == 4) [certs addObject:[NSData dataWithBytes:y.body length:(NSUInteger)(y.end - y.body)]];
            } else if (!found && [type isEqual:OID(0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 12, 10, 1, 1)]) {
                if (into(&v, &y) && after(&y, &v, &y) && after(&y, &v, &y) && y.tag == 4)          // version, algorithm, key
                    found = SecKeyCreateWithData((__bridge CFDataRef)[NSData dataWithBytes:y.body length:(NSUInteger)(y.end - y.body)], (__bridge CFDictionaryRef)@{
                        (__bridge id)kSecAttrKeyType: (__bridge id)kSecAttrKeyTypeRSA, (__bridge id)kSecAttrKeyClass: (__bridge id)kSecAttrKeyClassPrivate}, NULL);
            }
        }
    }
    SecKeyRef half = found ? SecKeyCopyPublicKey(found) : NULL;
    NSData *mine = publicOf(half), *fits = nil;
    if (half) CFRelease(half);
    for (NSData *d in certs) {
        SecCertificateRef c = SecCertificateCreateWithData(NULL, (__bridge CFDataRef)d);
        SecKeyRef k = c ? SecCertificateCopyKey(c) : NULL;
        if (!fits && mine && [publicOf(k) isEqual:mine]) fits = d;
        if (k) CFRelease(k);
        if (c) CFRelease(c);
    }
    if (fits) *key = found; else if (found) CFRelease(found);
    return fits;
}
static OSStatus keep(CFTypeRef thing) {
    OSStatus s = SecItemAdd((__bridge CFDictionaryRef)@{(__bridge id)kSecValueRef: (__bridge id)thing,
        (__bridge id)kSecAttrAccessible: (__bridge id)kSecAttrAccessibleWhenUnlockedThisDeviceOnly}, NULL);
    return s == errSecDuplicateItem ? 0 : s;
}
BOOL daisy_sign_keep(NSData *p12, NSString *password, NSError **error) {
    CFArrayRef items = NULL;
    OSStatus s = SecPKCS12Import((__bridge CFDataRef)p12, (__bridge CFDictionaryRef)@{(__bridge id)kSecImportExportPassphrase: password ?: @""}, &items);
    NSArray *got = CFBridgingRelease(items);
    if (s == errSecAuthFailed || s == errSecPkcs12VerifyFailure) { *error = fail(@"That password does not open this certificate."); return NO; }
    SecIdentityRef who = (__bridge SecIdentityRef)[got.firstObject objectForKey:(__bridge id)kSecImportItemIdentity];
    SecKeyRef key = NULL;
    NSData *cert = !s && who ? certificateOf(who) : openPlain(p12, &key);
    id held = CFBridgingRelease(key);
    if (!cert) { *error = fail(@"This file has no complete signing certificate (%d). Export it again, as a file that ends in .p12, from the tool that installed Transplant.", (int)s); return NO; }
    NSString *team = teamOf(cert), *own = daisy_sign_team();
    if (own && ![own isEqual:team]) {
        *error = fail(@"This certificate belongs to team %@, but Transplant was installed with one of team %@. Use the certificate that Transplant was installed with.", team ?: @"(none)", own);
        return NO;
    }
    NSDate *until = endOf(cert);
    if (until && until.timeIntervalSinceNow < 0) { *error = fail(@"This certificate has expired. Get the new one from the tool that installed Transplant."); return NO; }
    daisy_sign_forget();
    if (held) {         // iOS pairs the two in its keychain by the public key
        SecCertificateRef c = SecCertificateCreateWithData(NULL, (__bridge CFDataRef)cert);
        s = keep((__bridge SecKeyRef)held) ?: keep(c);
        CFRelease(c);
    } else s = keep(who);
    if (s) { *error = fail(@"The certificate could not be kept in the keychain (%d).", (int)s); return NO; }
    [NSUserDefaults.standardUserDefaults setObject:sha256(cert) forKey:keptKey];
    if (![keptCertificate() isEqual:cert]) { *error = fail(@"The keychain did not give the certificate back."); return NO; }
    NSArray *ours = certificatesIn(ownSignature());
    fprintf(stderr, "Transplant signing: certificate kept%s, %s\n", held ? " from a file without a password" : "", [ours containsObject:cert] ? "the one this app is signed with" : own ? "another one of this app's team" : "this app has no team");
    return YES;
}

// ---------------------------------------------------------------- the signature of a library

static NSData *blob(uint32_t magic, NSData *body) {
    uint32_t h[2] = {OSSwapHostToBigInt32(magic), OSSwapHostToBigInt32((uint32_t)body.length + 8)};
    return all(@[[NSData dataWithBytes:h length:8], body]);
}
static NSData *attribute(NSData *oid, NSData *value) { return seq(@[oid, tlv(0x31, value)]); }

/* directory: the code directory as it is in the file. */
static NSData *cmsOf(NSData *directory, SecIdentityRef who, NSArray<NSData *> *chain, NSError **error) {
    NSData *cert = certificateOf(who), *issuer = nil, *serial = nil, *digest = sha256(directory);
    if (!cert || !issuerOf(cert, &issuer, &serial)) { *error = fail(@"The certificate could not be read."); return nil; }
    NSData *plist = [NSPropertyListSerialization dataWithPropertyList:@{@"cdhashes": @[[digest subdataWithRange:NSMakeRange(0, 20)]]}
                                                              format:NSPropertyListXMLFormat_v1_0 options:0 error:error];
    NSDateFormatter *f = [NSDateFormatter new];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    f.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
    f.dateFormat = @"yyMMddHHmmss'Z'";
    NSArray *attributes = [@[
        attribute(OID(0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 9, 3), OID_DATA),
        attribute(OID(0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 9, 5), tlv(0x17, [[f stringFromDate:NSDate.date] dataUsingEncoding:NSASCIIStringEncoding])),
        attribute(OID(0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 9, 4), tlv(4, digest)),
        attribute(OID_APPLE_HASHES(1), tlv(4, plist)),
        attribute(OID_APPLE_HASHES(2), seq(@[OID_SHA256, tlv(4, digest)])),
    ] sortedArrayUsingComparator:^NSComparisonResult(NSData *a, NSData *b) {      // DER: a set is sorted by its bytes
        int c = memcmp(a.bytes, b.bytes, MIN(a.length, b.length));
        return c < 0 ? NSOrderedAscending : c > 0 ? NSOrderedDescending : a.length < b.length ? NSOrderedAscending : NSOrderedDescending;
    }];
    SecKeyRef key = NULL;
    if (SecIdentityCopyPrivateKey(who, &key) || !key) { *error = fail(@"The certificate's key is not there."); return nil; }
    CFErrorRef why = NULL;
    NSData *signature = SecKeyIsAlgorithmSupported(key, kSecKeyOperationTypeSign, kSecKeyAlgorithmRSASignatureMessagePKCS1v15SHA256)
        ? CFBridgingRelease(SecKeyCreateSignature(key, kSecKeyAlgorithmRSASignatureMessagePKCS1v15SHA256, (__bridge CFDataRef)tlv(0x31, all(attributes)), &why)) : nil;
    CFRelease(key);
    if (!signature) {
        NSError *e = CFBridgingRelease(why);
        *error = fail(@"The certificate's key did not sign: %@", e.localizedDescription ?: @"it is not an RSA key");
        return nil;
    }
    NSData *sha = seq(@[OID_SHA256, null()]), *one = tlv(2, [NSData dataWithBytes:"\1" length:1]);
    NSMutableArray *certificates = [NSMutableArray arrayWithObject:cert];
    for (NSData *c in chain) if (![certificates containsObject:c]) [certificates addObject:c];
    NSData *signer = seq(@[one, seq(@[issuer, serial]), sha, tlv(0xa0, all(attributes)),
                           seq(@[OID(0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 1, 1), null()]), tlv(4, signature)]);
    NSData *data = seq(@[one, tlv(0x31, sha), seq(@[OID_DATA]), tlv(0xa0, all(certificates)), tlv(0x31, signer)]);
    return seq(@[OID(0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 7, 2), tlv(0xa0, data)]);
}
/* What Apple issues certificates with, as far as this app has it. */
static NSArray<NSData *> *issuers(void) {
#ifdef DAISY_SIGN_TEST          // tests/ios/game_sign.m
    extern NSArray<NSData *> *testIssuers;
    if (testIssuers) return testIssuers;
#endif
    /* A sideloader may leave them out of its signature, so the app also brings Apple's (tools/build_library.py). */
    NSMutableArray *all = [certificatesIn(ownSignature()) mutableCopy];
    NSString *own = [NSBundle.mainBundle pathForResource:@"AppleIssuers" ofType:@"der"];
    NSData *d = own ? [NSData dataWithContentsOfFile:own] : nil;
    item c;
    for (const uint8_t *p = d.bytes, *stop = p + d.length; p < stop && readItem(p, stop, &c, 0); p = c.next) [all addObject:whole(&c)];
    return all;
}
/* The certificates from cert up to a root, out of `from`. The root itself may be missing: iOS has Apple's. nil when the one
 * that issued cert is not there. */
static NSArray<NSData *> *chainOf(NSData *cert, NSArray<NSData *> *from) {
    NSMutableArray *out = [NSMutableArray array];
    for (NSData *at = cert; out.count < 6;) {
        NSData *issuer = nil, *serial = nil, *next = nil;
        if (!issuerOf(at, &issuer, &serial)) return nil;
        if ([issuer isEqual:subjectOf(at)]) return out;
        for (NSData *c in from) if ([subjectOf(c) isEqual:issuer]) { next = c; break; }
        if (!next) return out.count ? out : nil;
        [out addObject:next];
        at = next;
    }
    return nil;
}

BOOL daisy_signed(NSURL *library) {
    DaisySignature *signature = signatureIn(library.fileSystemRepresentation);
    NSData *cert = keptCertificate();
    if (!daisy_sign_team()) return signature != nil;
    NSString *name = signature.identifier;
    return cert && name && [signingName(name) isEqual:name] && [daisy_sign_team() isEqual:signature.team] && [certificatesIn(signature) containsObject:cert];
}

enum { PAGE = 4096, HEAD = 88 };
static BOOL writeAll(int fd, const uint8_t *p, size_t n);
/* Copies the file to `out` with `top` in place of its start, and puts the hash of each page at `hashes`. It goes through a small
 * buffer: a game's code can be larger than any free part of an iPhone's addresses, so it is never mapped as a whole. What is
 * behind the file's end, up to limit, is zeros. */
static BOOL copyHashed(int in, uint64_t size, NSData *top, uint32_t limit, int out, uint8_t *hashes) {
    enum { PIECE = 1 << 22 };
    uint8_t *piece = malloc(PIECE);
    BOOL ok = piece != NULL;
    for (uint64_t at = 0; ok && at < limit; at += PIECE) {
        size_t n = (size_t)MIN((uint64_t)PIECE, limit - at), have = at < size ? (size_t)MIN((uint64_t)n, size - at) : 0;
        for (size_t got = 0; ok && got < have;) {
            ssize_t k = pread(in, piece + got, have - got, (off_t)(at + got));
            if (k < 0 && errno == EINTR) continue;
            if (k == 0) errno = EIO;
            ok = k > 0;
            got += ok ? (size_t)k : 0;
        }
        if (!ok) break;
        memset(piece + have, 0, n - have);
        if (at < top.length) memcpy(piece, (const uint8_t *)top.bytes + at, MIN(n, (size_t)(top.length - at)));
        uint8_t *to = hashes + 32 * (at / PAGE);
        dispatch_apply((n + 64 * PAGE - 1) / (64 * PAGE), DISPATCH_APPLY_AUTO, ^(size_t k) {
            for (size_t from = k * 64 * PAGE; from < n && from < (k + 1) * 64 * PAGE; from += PAGE)
                CC_SHA256(piece + from, (CC_LONG)MIN((size_t)PAGE, n - from), to + 32 * (from / PAGE));
        });
        ok = writeAll(out, piece, n);
    }
    free(piece);
    return ok;
}
static NSData *directoryOf(int in, uint64_t size, NSData *top, int out, uint32_t limit, const struct segment_command_64 *text, NSString *identifier, NSString *team, NSData *requirements) {
    const char *name = identifier.UTF8String, *whose = team.UTF8String;
    uint32_t pages = (limit + PAGE - 1) / PAGE, names = HEAD + (uint32_t)strlen(name) + 1, hashes = names + (whose ? (uint32_t)strlen(whose) + 1 : 0) + 64;
    NSMutableData *d = [NSMutableData dataWithLength:hashes + 32ull * pages];
    uint8_t *p = d.mutableBytes;
#define PUT(at, v) OSWriteBigInt32(p, at, (uint32_t)(v))
    PUT(0, 0xfade0c02); PUT(4, d.length); PUT(8, 0x20400); PUT(12, whose ? 0 : 2);    // 2: it names nobody
    PUT(16, hashes); PUT(20, HEAD); PUT(24, 2); PUT(28, pages); PUT(32, limit);
    p[36] = 32; p[37] = 2; p[39] = 12;                          // SHA-256, pages of 2^12
    PUT(48, whose ? names : 0);
    OSWriteBigInt64(p, 64, text->fileoff);
    OSWriteBigInt64(p, 72, text->filesize);
#undef PUT
    strcpy((char *)p + HEAD, name);
    if (whose) strcpy((char *)p + names, whose);
    memcpy(p + hashes - 64, sha256(requirements).bytes, 32);    // slot -2. Slot -1, an Info.plist, is not there: zeros
    return copyHashed(in, size, top, limit, out, p + hashes) ? d : nil;
}

static BOOL writeAll(int fd, const uint8_t *p, size_t n) {
    while (n) {
        ssize_t w = write(fd, p, MIN(n, (size_t)8 << 20));
        if (w < 0 && errno == EINTR) continue;
        if (w <= 0) return NO;
        p += w;
        n -= (size_t)w;
    }
    return YES;
}

static BOOL signOpen(int in, uint64_t size, const char *to, NSString *identifier, SecIdentityRef who, NSString *team, NSError **error) {
    struct mach_header_64 first = {0}, *h = &first;
    if (size < sizeof *h || pread(in, h, sizeof *h, 0) != sizeof *h || h->magic != MH_MAGIC_64 || h->cputype != CPU_TYPE_ARM64 || (h->filetype != MH_DYLIB && h->filetype != MH_BUNDLE) || h->sizeofcmds > size - sizeof *h) {
        *error = fail(@"The game's code is not an ARM64 library."); return NO; }
    // its load commands and room for one more. Only they change
    NSMutableData *top = [NSMutableData dataWithLength:(NSUInteger)MIN(size, sizeof *h + first.sizeofcmds + sizeof(struct linkedit_data_command))];
    uint8_t *file = top.mutableBytes;
    if (pread(in, file, top.length, 0) != (ssize_t)top.length) { *error = fail(@"The game's code could not be read: %s", strerror(errno)); return NO; }
    h = (void *)file;
    struct segment_command_64 *text = NULL, *linkedit = NULL;
    struct linkedit_data_command *signature = NULL;
    uint8_t *cmds = file + sizeof *h, *p = cmds, *stop = cmds + h->sizeofcmds;
    uint64_t room = size;                                       // where the first section's bytes start
    for (uint32_t i = 0; i < h->ncmds; i++) {
        struct load_command *lc = (void *)p;
        if (stop - p < 8 || lc->cmdsize < 8 || lc->cmdsize > stop - p) { *error = fail(@"The game's code is damaged."); return NO; }
        if (lc->cmd == LC_SEGMENT_64 && lc->cmdsize >= sizeof *text) {
            struct segment_command_64 *s = (void *)p;
            if (!strcmp(s->segname, "__TEXT")) text = s;
            if (!strcmp(s->segname, "__LINKEDIT")) linkedit = s;
            struct section_64 *x = (void *)(s + 1);
            for (uint32_t k = 0; k < s->nsects && (uint8_t *)(x + k + 1) <= p + lc->cmdsize; k++) if (x[k].offset && x[k].size) room = MIN(room, x[k].offset);
        }
        if (lc->cmd == LC_CODE_SIGNATURE && lc->cmdsize >= sizeof *signature) signature = (void *)p;
        p += lc->cmdsize;
    }
    if (!text || !linkedit || linkedit->fileoff + linkedit->filesize != size) { *error = fail(@"The game's code is not laid out as expected."); return NO; }
    uint64_t end = signature ? signature->dataoff : size, limit = (end + 15) & ~15ull;
    if (end > size || end < linkedit->fileoff || limit > 0xf0000000) { *error = fail(@"The game's code is damaged or larger than 3.7 GB."); return NO; }
    if (!signature) {
        if (sizeof *h + h->sizeofcmds + sizeof *signature > room) { *error = fail(@"This game cannot be signed. Make it again on your Mac."); return NO; }
        signature = (void *)stop;
        *signature = (struct linkedit_data_command){.cmd = LC_CODE_SIGNATURE, .cmdsize = sizeof *signature};
        h->ncmds++;
        h->sizeofcmds += sizeof *signature;
    }
    NSData *cert = who ? certificateOf(who) : nil;
    NSArray *chain = who ? chainOf(cert, issuers()) : @[];
    if (!chain) { *error = fail(@"Transplant does not know who issued this certificate. Use the one that Transplant was installed with."); return NO; }
    NSData *none = [NSData dataWithBytes:"\0\0\0\0" length:4], *requirements = blob(0xfade0c01, none);
    size_t extra = 0;
    for (NSData *c in chain) extra += c.length;
    size_t names = identifier.length + team.length + 2;
    uint32_t space = (uint32_t)((HEAD + names + 64 + 32 * ((limit + PAGE - 1) / PAGE) + 64 + requirements.length + (who ? 8192 + cert.length + extra : 0) + 15) & ~15ull);
    signature->dataoff = (uint32_t)limit;
    signature->datasize = space;
    linkedit->filesize = limit + space - linkedit->fileoff;
    linkedit->vmsize = (linkedit->filesize + 0x3fff) & ~0x3fffull;

    int fd = open(to, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0700);
    NSData *directory = fd < 0 ? nil : directoryOf(in, size, top, fd, (uint32_t)limit, text, identifier, team, requirements);
    if (!directory) { *error = fail(@"The signed game could not be written: %s", strerror(errno)); if (fd >= 0) close(fd); return NO; }
    NSMutableArray<NSData *> *parts = [@[directory, requirements] mutableCopy];
    if (who) {
        NSData *cms = cmsOf(directory, who, chain, error);
        if (!cms) { close(fd); return NO; }
        [parts addObject:blob(0xfade0b01, cms)];
    }
    static const uint32_t slots[] = {0, 2, 0x10000};
    NSMutableData *index = [NSMutableData data], *body = [NSMutableData data];
    uint32_t at = 12 + 8 * (uint32_t)parts.count, n = OSSwapHostToBigInt32((uint32_t)parts.count);
    [index appendBytes:&n length:4];
    for (NSUInteger i = 0; i < parts.count; i++) {
        uint32_t row[2] = {OSSwapHostToBigInt32(slots[i]), OSSwapHostToBigInt32(at)};
        [index appendBytes:row length:8];
        [body appendData:parts[i]];
        at += (uint32_t)parts[i].length;
    }
    [index appendData:body];
    NSMutableData *super = [blob(0xfade0cc0, index) mutableCopy];
    if (super.length > space) { *error = fail(@"The signature is larger than expected (%lu of %u bytes).", (unsigned long)super.length, space); close(fd); return NO; }
    super.length = space;
    BOOL ok = writeAll(fd, super.bytes, super.length);
    if (!ok) *error = fail(@"The signed game could not be written: %s", strerror(errno));
    close(fd);
    return ok;
}

BOOL daisy_sign(NSURL *library, NSString *identifier, NSError **error) {
    NSString *team = daisy_sign_team();
    SecIdentityRef who = team ? copyIdentity() : NULL;
    if (team && !who) { *error = fail(@"Add your signing certificate first."); return NO; }
    double start = NSProcessInfo.processInfo.systemUptime;
    NSString *to = [library.path stringByAppendingString:@".signing"];
    int fd = open(library.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    struct stat st = {0};
    BOOL ok = NO;
    if (fd < 0 || fstat(fd, &st)) *error = fail(@"The game's code could not be opened: %s", strerror(errno));
    else ok = signOpen(fd, (uint64_t)st.st_size, to.fileSystemRepresentation, signingName(identifier), who, team, error);
    if (fd >= 0) close(fd);
    if (who) CFRelease(who);
    // a file of its own: the kernel keeps what it knows of a signature with the file it was read from
    if (ok && rename(to.fileSystemRepresentation, library.fileSystemRepresentation)) { ok = NO; *error = fail(@"The signed game could not be kept: %s", strerror(errno)); }
    if (!ok) unlink(to.fileSystemRepresentation);
    fprintf(stderr, "Transplant signing: %s, as %s, %lld bytes, %s in %.2f s\n", identifier.UTF8String, signingName(identifier).UTF8String, (long long)st.st_size,
            ok ? team ? "signed" : "signed for a simulator" : (*error).localizedDescription.UTF8String, NSProcessInfo.processInfo.systemUptime - start);
    return ok;
}
