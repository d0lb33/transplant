/* certificate <folder>: takes the made-up certificates of certificate.sh into a simulator's keychain as the app does, also from a
 * .p12 as SideStore writes it: no password, no checksum. */
#include "../../ios/GameSign.m"

NSArray<NSData *> *testIssuers;
#define MUST(ok, ...) do { if (!(ok)) { fprintf(stderr, __VA_ARGS__); fputc('\n', stderr); return 1; } } while (0)
static NSData *info(NSData *content) { return seq(@[OID_DATA, tlv(0xa0, tlv(4, content))]); }
static NSData *plain(NSData *cert, NSData *pkcs8) {
    NSData *c = seq(@[OID(0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 12, 10, 1, 3), tlv(0xa0, seq(@[OID(0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 9, 22, 1), tlv(0xa0, tlv(4, cert))]))]);
    NSData *k = seq(@[OID(0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 12, 10, 1, 1), tlv(0xa0, pkcs8)]);
    return seq(@[tlv(2, [NSData dataWithBytes:"\3" length:1]), info(seq(@[info(seq(@[k])), info(seq(@[c]))]))]);
}
int main(int argc, char **argv) {
    @autoreleasepool {
        MUST(argc == 2, "usage");
        NSData *(^file)(NSString *) = ^(NSString *n) { return [NSData dataWithContentsOfFile:[@(argv[1]) stringByAppendingPathComponent:n]]; };
        NSData *cert = file(@"l.der"), *made = plain(cert, file(@"l.pk8"));
        testIssuers = @[file(@"i.der"), file(@"ca.der")];
        NSError *e = nil;
        CFArrayRef items = NULL;
        MUST(SecPKCS12Import((__bridge CFDataRef)made, (__bridge CFDictionaryRef)@{(__bridge id)kSecImportExportPassphrase: @"x"}, &items) == errSecDecode, "iOS opens such a file now");
        NSMutableDictionary *good = [@{@"with a password": file(@"t.p12"), @"without one": made} mutableCopy];
        NSData *other = file(@"sidestore.p12");
        if (other) good[@"made by SideStore's own code"] = other;
        for (NSString *name in good) for (int i = 0; i < 2; i++) {          // twice: the second one takes the first one's place
            MUST(daisy_sign_keep(good[name], @"test", &e), "%s: %s", name.UTF8String, e.localizedDescription.UTF8String);
            MUST([daisy_sign_name() isEqual:@"Test Developer"] && daisy_sign_until().timeIntervalSinceNow > 0, "%s: it reads back wrong", name.UTF8String);
            SecIdentityRef who = copyIdentity();
            NSString *lib = [@(argv[1]) stringByAppendingPathComponent:@"lib.dylib"];
            int fd = open(lib.fileSystemRepresentation, O_RDONLY);
            MUST(signOpen(fd, file(@"lib.dylib").length, [lib stringByAppendingString:@".signed"].fileSystemRepresentation, @"x", who, @"TESTTEAM01", &e), "%s: %s", name.UTF8String, e.localizedDescription.UTF8String);
            CFRelease(who); close(fd);
            if (i) { daisy_sign_forget(); MUST(!daisy_sign_name() && !copyIdentity(), "%s: it is still there", name.UTF8String); }
        }
        MUST(!daisy_sign_keep(file(@"t.p12"), @"wrong", &e) && [e.localizedDescription containsString:@"password"], "a wrong password was taken");
        MUST(!daisy_sign_keep(plain(cert, file(@"other.pk8")), @"", &e) && !daisy_sign_name(), "a key of another certificate was taken");
        for (NSUInteger n = 0; n < made.length; n += 7) MUST(!daisy_sign_keep([made subdataWithRange:NSMakeRange(0, n)], @"", &e), "a file that was cut off at %lu was taken", (unsigned long)n);
        for (NSUInteger n = 0; n < 200; n++) { NSMutableData *d = [made mutableCopy]; ((uint8_t *)d.mutableBytes)[n] ^= 0xff; SecKeyRef k = NULL; openPlain(d, &k); if (k) CFRelease(k); }
        setenv("DAISY_TEST_TEAM", "OTHERTEAM1", 1);
        MUST(!daisy_sign_keep(made, @"", &e) && [e.localizedDescription containsString:@"TESTTEAM01"], "a certificate of another team was taken");
        puts("certificates: passed");
    }
    return 0;
}
