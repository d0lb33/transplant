/* game_sign <identity.p12, password "test"> <package.transplant> <new folder> [issuer.der ...]: unpacks a package and signs its
 * library, and its launcher if it has one, as the app does on a device (ios/game_import.m, ios/GameSign.m), with a made-up identity that stays in memory.
 * With - for the identity it signs for nobody, which this Mac and a simulator run. They run nothing with a made-up one. */
#include <unistd.h>
static size_t bytesRead;
static ssize_t countedRead(int fd, void *p, size_t length, off_t at) {
    bytesRead += length;
    return pread(fd, p, length, at);
}
#define pread countedRead
#include "../../ios/GameSign.m"
#undef pread
#import "../../ios/game_import.h"

NSArray<NSData *> *testIssuers;
#define MUST(ok, ...) do { if (!(ok)) { fprintf(stderr, __VA_ARGS__); fputc('\n', stderr); return 1; } } while (0)

/* Both CodeDirectory sizes from the iPhone sharing crashes. Only the two strings
 * and their offsets should be needed, even for millions of bytes of page hashes. */
static BOOL signBytes(NSData *file, NSString *to, SecIdentityRef who, NSString *team, NSError **e) {     // from a file, as the app does
    NSString *from = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    if (![file writeToFile:from options:0 error:e]) return NO;
    int fd = open(from.fileSystemRepresentation, O_RDONLY);
    BOOL ok = signOpen(fd, file.length, to.fileSystemRepresentation, @"local.test.game", who, team, e);
    close(fd); unlink(from.fileSystemRepresentation);
    return ok;
}
static int largeDirectories(void) {
    FILE *tmp = tmpfile();
    MUST(tmp, "no temporary signature file");
    int fd = fileno(tmp);
    for (NSNumber *size in @[@2257824, @2782752]) {
        uint32_t length = size.unsignedIntValue + 20;
        uint8_t bytes[160] = {0};
        OSWriteBigInt32(bytes, 0, 0xfade0cc0);
        OSWriteBigInt32(bytes, 4, length);
        OSWriteBigInt32(bytes, 8, 1);
        OSWriteBigInt32(bytes, 16, 20);
        uint8_t *cd = bytes + 20;
        OSWriteBigInt32(cd, 0, 0xfade0c02);
        OSWriteBigInt32(cd, 4, length - 20);
        OSWriteBigInt32(cd, 8, 0x20400);
        OSWriteBigInt32(cd, 20, 88);
        OSWriteBigInt32(cd, 48, 104);
        strcpy((char *)cd + 88, "local.test.game");
        strcpy((char *)cd + 104, "TESTTEAM01");
        MUST(!ftruncate(fd, length) && pwrite(fd, bytes, sizeof bytes, 0) == sizeof bytes, "fixture write");
        bytesRead = 0;
        DaisySignature *sig = signatureAt(fd, 0, length);
        MUST([sig.identifier isEqual:@"local.test.game"] && [sig.team isEqual:@"TESTTEAM01"], "missing names");
        MUST(bytesRead < 4096, "read %zu bytes for two names", bytesRead);
        printf("CodeDirectory %u: read %zu bytes\n", length - 20, bytesRead);
        MUST(!ftruncate(fd, length - 1) && !signatureAt(fd, 0, length), "accepted truncated signature");
        OSWriteBigInt32(cd, 4, length);
        MUST(!ftruncate(fd, length) && pwrite(fd, bytes, sizeof bytes, 0) == sizeof bytes, "fixture write");
        MUST(!signatureAt(fd, 0, length), "accepted directory extending beyond signature");
    }
    fclose(tmp);
    return 0;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (largeDirectories()) return 1;
        MUST(argc > 3, "usage");
        NSURL *folder = [NSURL fileURLWithPath:@(argv[3]) isDirectory:YES], *lib = [folder URLByAppendingPathComponent:@"game.dylib"];
        [NSFileManager.defaultManager createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:nil];
        NSError *e = nil;
        int zip = open(argv[2], O_RDONLY);
        MUST(daisy_unpack_game(zip, folder, &e), "%s", e.localizedDescription.UTF8String);
        close(zip);
        NSURL *launcher = [folder URLByAppendingPathComponent:@"Frameworks/GuestLauncher.dylib"];
        NSURL *guest = [folder URLByAppendingPathComponent:@"Frameworks/MacGame.dylib"];
        NSMutableArray *code = [NSMutableArray arrayWithObject:lib];
        for (NSURL *other in @[launcher, guest]) if ([other checkResourceIsReachableAndReturnError:nil]) [code addObject:other];
        for (NSURL *u in code) MUST(!signatureIn(u.fileSystemRepresentation), "the package was signed already");
        if (!strcmp(argv[1], "-")) {
            for (NSURL *u in code) MUST(daisy_sign(u, @"local.test.game", &e), "%s", e.localizedDescription.UTF8String);
            return 0;
        }
        CFArrayRef items = NULL;
        OSStatus s = SecPKCS12Import((__bridge CFDataRef)[NSData dataWithContentsOfFile:@(argv[1])],
            (__bridge CFDictionaryRef)@{(__bridge id)kSecImportExportPassphrase: @"test", (__bridge id)kSecImportToMemoryOnly: @YES}, &items);
        MUST(!s, "the identity did not open (%d)", (int)s);
        NSArray *opened = CFBridgingRelease(items);
        SecIdentityRef who = (__bridge SecIdentityRef)opened.firstObject[(__bridge id)kSecImportItemIdentity];
        NSData *cert = certificateOf(who);
        NSMutableArray *from = [NSMutableArray array];
        for (int i = 4; i < argc; i++) [from addObject:[NSData dataWithContentsOfFile:@(argv[i])]];
        testIssuers = from;
        MUST(endOf(cert).timeIntervalSinceNow > 0, "the last day was not read");
        MUST(!chainOf(cert, @[]) && chainOf(cert, from).count == from.count, "the chain is wrong");
        /* twice: the second time there is a signature to replace */
        for (int i = 0; i < 2; i++) for (NSURL *u in code) {
            NSMutableData *file = [NSMutableData dataWithContentsOfURL:u];
            MUST(signBytes(file, u.path, who, teamOf(cert), &e), "%s", e.localizedDescription.UTF8String);
        }
        DaisySignature *signature = signatureIn(lib.fileSystemRepresentation);
        MUST([signature.team isEqual:@"TESTTEAM01"] && certificatesIn(signature).count == 1 + from.count, "the signature reads back wrong");
        MUST([signature.identifier isEqual:@"local.test.game"] && !appIdentifierIn(signature.entitlements), "the name reads back wrong");
        /* a library is signed under the app ID of the app's entitlements, unless that stands for many */
        for (NSString *full in @[@"TESTTEAM01.local.app.TESTTEAM01", @"TESTTEAM01.*"]) {
            NSData *x = [NSPropertyListSerialization dataWithPropertyList:@{@"application-identifier": full} format:NSPropertyListXMLFormat_v1_0 options:0 error:nil];
            NSString *got = appIdentifierIn(blob(0xfade7171, x));
            MUST([full hasSuffix:@"*"] ? !got : [got isEqual:@"local.app.TESTTEAM01"], "the app ID reads back wrong: %s", got.UTF8String);
        }
        /* what is no library is refused, and says so */
        NSMutableData *junk = [NSMutableData dataWithLength:100000];
        MUST(!signBytes(junk, @"/dev/null", who, @"T", &e) && e, "junk was signed");
        puts("game signing: passed");
    }
    return 0;
}
