/* A Direct3D 12 shader that the app was not built with, converted while the program runs (part of d3d12.h).
   A Mac app carries Apple's converter as a program of its own (Contents/Helpers/conv12, from app/convert.sh or
   tools/build_ios.py). The request alone goes to a temporary folder, and the result to <learn>/LIVE12, where the next start
   finds it. That folder gets another name when shaders are converted in another way (tools/msc12/target_os.c). One takes about 20 ms, on the thread that makes the pipeline. iOS starts no other programs, so there a missing
   shader stays missing.
   Apple's converter reads DXIL. A program may also give Direct3D 12 the bytecode of shader model 5 (DXBC), as Unity does: Microsoft's dxbc2dxil, beside conv12,
   makes DXIL of it first. */
#define LIVE12 "out2"
#include <spawn.h>
#include <sys/wait.h>
extern char **environ;
static pthread_mutex_t live12m = PTHREAD_MUTEX_INITIALIZER; static pthread_cond_t live12c = PTHREAD_COND_INITIALIZER;
static NSMutableDictionary *live12s;    /* name -> @0 being converted, @1 done, @2 failed: not tried again in this run */
static int run12(const char *tool, const char *in, const char *out, int apple) {   /* apple: with the settings of target_os.c */
    char *argv[] = {(char *)tool, (char *)in, (char *)out, 0}, **env = environ;
#if TARGET_OS_MACCATALYST
    /* Mac Catalyst loads iOS libraries. The converter asks for macOS ones, and ignores where some views of buffers start, unless tools/msc12/target_os.c is in it. */
    char lib[1200]; snprintf(lib, sizeof lib, "DYLD_INSERT_LIBRARIES=%s/Contents/Frameworks/libdaisytarget.dylib", [NSBundle mainBundle].bundlePath.fileSystemRepresentation);
    int n = 0; while (environ[n]) n++; env = calloc(n + 4, sizeof *env); if (!env) return 0; int k = 0;
    for (int i = 0; i < n; i++) if (strncmp(environ[i], "DYLD_", 5) && strncmp(environ[i], "DAISY_SC_", 9)) env[k++] = environ[i];
    if (apple) { env[k++] = lib; env[k++] = "DAISY_SC_OS=1"; env[k++] = "DAISY_SC_MIN=18.0.0"; }
#endif
    posix_spawn_file_actions_t fa; posix_spawn_file_actions_init(&fa); posix_spawn_file_actions_addopen(&fa, 1, "/dev/null", O_WRONLY, 0);   /* a line for each shader */
    pid_t pid; int ok = !posix_spawn(&pid, tool, &fa, 0, argv, env); posix_spawn_file_actions_destroy(&fa);
    if (env != environ) free(env);
    if (!ok) return 0;
    uint64_t t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW); int st = 0, r;     /* bounded: 30 s */
    while ((r = waitpid(pid, &st, WNOHANG)) != pid) {
        if (r < 0 && errno != EINTR) return 0;
        if (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0 > 30000000000ull) { kill(pid, SIGKILL); waitpid(pid, &st, 0); fprintf(stderr, "d3d12: the shader converter took over 30 s\n"); return 0; }
        usleep(1000); }
    return WIFEXITED(st) && !WEXITSTATUS(st); }
/* a whole shader container without DXIL */
static int older12(const void *code, uint64_t n) {
    const uint8_t *c = code; uint32_t count, at; if (n < 36 || memcmp(c, "DXBC", 4)) return 0; memcpy(&count, c + 28, 4); if (!count || count > 64 || 32 + 4 * (uint64_t)count > n) return 0;
    int found = 0; for (uint32_t i = 0; i < count; i++) { memcpy(&at, c + 32 + 4 * i, 4); if ((uint64_t)at + 8 > n) return 0; if (!memcmp(c + at, "DXIL", 4)) return 0; found |= !memcmp(c + at, "SHEX", 4) || !memcmp(c + at, "SHDR", 4); }
    return found; }
static int convert12(const char *tool, const char *dir, const char *k, uint64_t h0, uint64_t rh, int emu, int older) {
    char t[1200], a[1300], d[1300], q[1300], r[1300], out[1200]; snprintf(t, sizeof t, "%s/live-XXXXXX", dir); if (!mkdtemp(t)) return 0;
    snprintf(out, sizeof out, "%s/" LIVE12, dir); mkdir(out, 0755);
    snprintf(a, sizeof a, "%s/%016llx.dxc", dir, h0); snprintf(d, sizeof d, "%s/%016llx.dxc", t, h0); int ok;
    if (older) { char first[1100]; snprintf(first, sizeof first, "%.*sdxbc2dxil", (int)(strrchr(tool, '/') + 1 - tool), tool); ok = !access(first, X_OK) && run12(first, a, d, 0) && !access(d, R_OK); } else ok = !link(a, d);
    snprintf(a, sizeof a, "%s/%016llx.rts", dir, rh); snprintf(r, sizeof r, "%s/%016llx.rts", t, rh); ok = ok && !link(a, r);
    snprintf(q, sizeof q, "%s/%s_%016llx_%016llx.%s", t, k, h0, rh, emu ? "reqg" : "req"); int fd = ok ? open(q, O_CREAT | O_WRONLY, 0644) : -1; ok = fd >= 0; if (fd >= 0) close(fd);
    ok = ok && run12(tool, t, out, 1);
    unlink(d); unlink(r); unlink(q); rmdir(t);
    if (ok) { snprintf(a, sizeof a, "%s/%s_%016llx_%016llx%s.metallib", out, k, h0, rh, emu ? "_g" : ""); ok = !access(a, R_OK); }   /* the converter also ends well without a result */
    return ok; }
/* 1: <learn>/LIVE12 has it now. Threads that ask for one shader at a time get one conversion. */
static int conv12_now(const char *dir, const char *k, uint64_t h0, uint64_t rh, int emu, int older) {
    static char tool[1024]; static dispatch_once_t once; static int there;
    dispatch_once(&once, ^{ snprintf(tool, sizeof tool, "%s/Contents/Helpers/conv12", [NSBundle mainBundle].bundlePath.fileSystemRepresentation); there = !access(tool, X_OK); });
    if (!there) return 0;
    NSString *nm = [NSString stringWithFormat:@"%s_%016llx_%016llx%s", k, h0, rh, emu ? "_g" : ""];
    pthread_mutex_lock(&live12m); if (!live12s) live12s = [NSMutableDictionary new]; NSNumber *was = live12s[nm];
    if (was) { while (!(was = live12s[nm]).intValue) pthread_cond_wait(&live12c, &live12m); int st = was.intValue; pthread_mutex_unlock(&live12m); return st == 1; }
    live12s[nm] = @0; pthread_mutex_unlock(&live12m);
    int ok = convert12(tool, dir, k, h0, rh, emu, older); static _Atomic int said; if (ok && said++ < 20) fprintf(stderr, "d3d12: converted %s now\n", nm.UTF8String);
    pthread_mutex_lock(&live12m); live12s[nm] = ok ? @1 : @2; pthread_cond_broadcast(&live12c); pthread_mutex_unlock(&live12m); return ok; }
/* The first 20 missing shaders are named. After that the log says how many there are, each time the number doubles. */
static void missing12(const char *nm, const void *code, uint64_t n, const char *more) {
    static NSMutableSet *seen; static NSUInteger next = 40; pthread_mutex_lock(&live12m); if (!seen) seen = [NSMutableSet new];
    NSString *s = @(nm); if ([seen containsObject:s]) { pthread_mutex_unlock(&live12m); return; }
    [seen addObject:s]; NSUInteger c = seen.count; int tell = c >= next; if (tell) next *= 2; pthread_mutex_unlock(&live12m);
    if (c <= 20) fprintf(stderr, "d3d12: MISSING SHADER %s (%.4s, %llu bytes)\n%s", nm, (const char *)code, n, more);
    else if (tell) fprintf(stderr, "d3d12: %lu shaders are missing so far. What uses them is not drawn\n", (unsigned long)c); }
