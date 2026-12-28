/* A Direct3D 12 shader that the app was not built with, made on the device (part of d3d12.h). Off unless the build has it (DAISY_MAKE12, from
   tools/build_ios.py --device-shaders). dxil_metal.cpp writes Metal source for it and Metal compiles that. The result has the shader's own list of
   resources, like the prepared ones of d3d12_own.h, so one result serves every root signature. The source stays in <learn>/made, or the app's caches on iOS, for the
   next launch, under the shader's hash and the version of the translator, and iOS keeps what it compiled from it. The threads that make pipelines
   (d3d12_pipes.h) do the work. What cannot be made is logged with the reason and is missing, as without this. W64_MAKE12: 0 turns it off, "first" has
   it before Apple's converter of a Mac app. */
static int make12_first(void) { static int is = -1; if (is < 0) { const char *e = getenv("W64_MAKE12"); is = e && !strcmp(e, "first"); } return is; }
#if DAISY_MAKE12
#include "dxil_metal.h"
#include <mach/mach_time.h>
static pthread_mutex_t made12m = PTHREAD_MUTEX_INITIALIZER; static pthread_cond_t made12c = PTHREAD_COND_INITIALIZER; static NSMutableDictionary *made12s;   /* name -> @0 being made, @2 cannot be made */
static double ms12(uint64_t since) { return (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - since) / 1e6; }
/* iOS has no learn folder. The app's caches keep them there, as for Direct3D 11: iOS may empty those when it needs room, and they are then made again */
static NSString *made12_folder(void) { const char *dir = getenv("W64_LEARN_DIR"); if (dir) return [@(dir) stringByAppendingPathComponent:@"made"];
#if TARGET_OS_IOS && !TARGET_OS_MACCATALYST
    return [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"Direct3D 12 shaders"];
#else
    return nil;
#endif
}
/* note, a line end, source: packed */
static NSString *made12_read(NSString *at, NSString **note) { NSData *d = [[NSData dataWithContentsOfFile:at] decompressedDataUsingAlgorithm:NSDataCompressionAlgorithmLZFSE error:nil]; NSString *s = d ? [[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] autorelease] : nil; NSRange r = s ? [s rangeOfString:@"\n"] : (NSRange){NSNotFound, 0}; if (r.location == NSNotFound) return nil; *note = [s substringToIndex:r.location]; return [s substringFromIndex:r.location + 1]; }
static id<MTLFunction> made12_compile(NSString *src, NSString **why) {
    MTLCompileOptions *o = [[MTLCompileOptions new] autorelease]; o.languageVersion = MTLLanguageVersion3_1; o.mathMode = MTLMathModeRelaxed; o.preserveInvariance = YES; NSError *e = nil;
    id<MTLLibrary> l = [g_dev newLibraryWithSource:src options:o error:&e]; id<MTLFunction> f = [l newFunctionWithName:@"main0"]; [l release]; if (!f) *why = e.localizedDescription ?: @"no entry point"; return f; }
static NSDictionary *made12(const char *k, const void *code, uint64_t n, uint64_t h, const t12 *rs, id<MTLFunction> *fn, struct own12 **map) { @autoreleasepool {
    static int off = -1; if (off < 0) { const char *e = getenv("W64_MAKE12"); off = e && !strcmp(e, "0"); } if (off || (strcmp(k, "vs") && strcmp(k, "ps") && strcmp(k, "pd") && strcmp(k, "cs"))) return nil;
    NSString *nm = [NSString stringWithFormat:@"%s_%016llx_%d", k, h, DXIL_METAL_VERSION]; NSString *keep = made12_folder(), *at = [keep stringByAppendingPathComponent:nm];
    pthread_mutex_lock(&made12m); if (!made12s) made12s = [NSMutableDictionary new]; NSNumber *was; while ((was = made12s[nm]) && !was.intValue) pthread_cond_wait(&made12c, &made12m); if (!was) made12s[nm] = @0; pthread_mutex_unlock(&made12m); if (was) return nil;
    uint64_t t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW); NSString *note = nil, *why = nil, *src = keep ? made12_read(at, &note) : nil; int kept = src != nil; double read = 0; id<MTLFunction> f = nil; if (src) f = made12_compile(src, &why);
    if (!f) { kept = 0; t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW); dxil_metal_result r; if (dxil_metal(k, code, n, &r)) { src = @(r.source); note = @(r.note); read = ms12(t0); f = made12_compile(src, &why); } else why = @(r.why ?: "no reason given"); dxil_metal_free(&r);
        if (f && keep) { [NSFileManager.defaultManager createDirectoryAtPath:keep withIntermediateDirectories:YES attributes:nil error:nil]; [[[[NSString stringWithFormat:@"%@\n%@", note, src] dataUsingEncoding:NSUTF8StringEncoding] compressedDataUsingAlgorithm:NSDataCompressionAlgorithmLZFSE error:nil] writeToFile:at atomically:YES]; } }
    double all = ms12(t0); NSDictionary *info = f ? [NSJSONSerialization JSONObjectWithData:[note dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil] : nil; struct own12 *o = [info isKindOfClass:NSDictionary.class] ? own_map(info[@"own"], k, rs) : 0;
    pthread_mutex_lock(&made12m); static int good, again, bad, tellat = 40; static double sum, most; if (f) { if (kept) again++; else { good++; sum += all; if (all > most) most = all; } [made12s removeObjectForKey:nm]; } else { bad++; made12s[nm] = @2; } int g = good, b = bad; double s = sum, m = most; int tell = g >= tellat && !kept; if (tell) tellat *= 2; pthread_cond_broadcast(&made12c); pthread_mutex_unlock(&made12m);
    if (f && !kept && g <= 20) fprintf(stderr, "d3d12: made %s here in %.0f ms (%.0f of them to translate it)\n", nm.UTF8String, all, read); if (tell) fprintf(stderr, "d3d12: made %d shaders here so far, %.0f ms each and at most %.0f\n", g, s / g, m);
    if (!f && b <= 40) fprintf(stderr, "d3d12: cannot make %s here: %.300s\n", nm.UTF8String, why.UTF8String ?: "?");
    if (!f || !o) { [f release]; free(o); return nil; } *fn = f; *map = o; return [info retain]; } }
#endif
