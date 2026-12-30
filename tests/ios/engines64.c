/* w64/engines.c, w64/gap.c and the name lookup of w64/loader.c together: each function is asked for as a game asks for it. */
#include "../../w64/loader.c"
#include <assert.h>
#include <math.h>
#include <pthread.h>
#include <time.h>
#include <unistd.h>
#undef NDEBUG
static __thread uint32_t teb[1024];
#define LAST teb[0x68 / 4]
uint8_t w64_missing_tab[16]; int w64_plugin_mode;
/* the runtime around them */
typedef struct { uint32_t (*f)(void *); void *a; } start; static int threads_fail;
static void *enter(void *p) { start s = *(start *)p; free(p); s.f(s.a); return 0; }
uint64_t w64_thread(void *f, void *a, uint32_t *id, uint64_t stk) { if (threads_fail) return 0; pthread_t t; start *s = malloc(sizeof *s); *s = (start){(uint32_t (*)(void *))f, a}; if (pthread_create(&t, 0, enter, s)) return 0; pthread_detach(t); return 1; }
uint64_t a64_call64(uint64_t f, int n, const uint64_t *a) { assert(n == 3); return ((uint64_t (*)(uint64_t, uint64_t, uint64_t))f)(a[0], a[1], a[2]); }
W64(KERNEL32, GetStringTypeW, int, uint32_t t, const uint16_t *s, int n, uint16_t *o) { for (int i = 0; i < n; i++) o[i] = s[i] + t; return 1; }
W64(KERNEL32, GetEnvironmentStringsW, uint16_t *, void) { static const uint16_t e[] = u"A=1\0PATH=C:\\x\0"; uint16_t *o = malloc(sizeof e); return memcpy(o, e, sizeof e); }
W64(KERNEL32, FreeEnvironmentStringsW, int, void *p) { free(p); return 1; }
static uint32_t wait_answer; W64(KERNEL32, WaitForMultipleObjects, uint32_t, uint32_t n, void **h, int all, uint32_t ms) { return wait_answer; }
W64(msvcrt, _isctype, int, int c, int m) { return c == 'A' && m == 1; }
W64(msvcrt, _stat64, int, const char *p, uint8_t *o) { if (*p == '-') return -1; for (int i = 0; i < 56; i++) o[i] = 0; int64_t size = 5000000000ll, t = 1700000000; memcpy(o + 24, &size, 8); for (int i = 0; i < 3; i++) { int64_t v = t + i; memcpy(o + 32 + 8 * i, &v, 8); } return 0; }
W64(dsound, DirectSoundCreate8, uint32_t, void *a, void **b, void *c) { return 7; }

#define F(dll, name, ret, ...) ((ret (*)(__VA_ARGS__))need(dll, name))
static void *need(const char *dll, const char *name) { void *f = find_native(dll, name); if (!f) { fprintf(stderr, "no %s!%s\n", dll, name); abort(); } return f; }
static int same(const uint16_t *a, const uint16_t *b) { for (; *a == *b; a++, b++) if (!*a) return 1; return 0; }

static void names(void) {
    const char *cm = "CFGMGR32.dll";
    uint32_t node = 0, parent = 99, len = 0;
    char id[32] = "unchanged";
    uint16_t wide[32];
    assert(F(cm, "CM_Locate_DevNodeA", uint32_t, uint32_t *, const char *, uint32_t)(&node, NULL, 0) == 0 && node);
    assert(F(cm, "CM_Get_Parent", uint32_t, uint32_t *, uint32_t, uint32_t)(&parent, node, 0) == 0xd && parent == 99);
    assert(F(cm, "CM_Get_Device_ID_Size", uint32_t, uint32_t *, uint32_t, uint32_t)(&len, node, 0) == 0 && len < sizeof id);
    assert(F(cm, "CM_Get_Device_IDA", uint32_t, uint32_t, char *, uint32_t, uint32_t)(node, id, len, 0) == 0x1a && !strcmp(id, "unchanged"));
    assert(F(cm, "CM_Get_Device_IDA", uint32_t, uint32_t, char *, uint32_t, uint32_t)(node, id, len+1, 0) == 0 && !strcmp(id, "HTREE\\ROOT\\0"));
    assert(F(cm, "CM_Get_Device_IDW", uint32_t, uint32_t, uint16_t *, uint32_t, uint32_t)(node, wide, len+1, 0) == 0);
    assert(F(cm, "CM_Locate_DevNodeW", uint32_t, uint32_t *, uint16_t *, uint32_t)(&parent, wide, 0) == 0 && parent == node);
    assert(F(cm, "CM_Locate_DevNodeA", uint32_t, uint32_t *, const char *, uint32_t)(&node, "USB\\missing", 0) == 0xd);
    assert(F(cm, "CM_Get_Parent", uint32_t, uint32_t *, uint32_t, uint32_t)(NULL, node, 0) == 3);
    assert(F(cm, "CM_Get_Parent", uint32_t, uint32_t *, uint32_t, uint32_t)(&parent, node, 1) == 4);
    const char *k32[] = {"EnumProcesses", "EnumProcessModules", "GetModuleBaseNameW", "GetModuleInformation"};
    for (int i = 0; i < 4; i++) { char k[64]; snprintf(k, 64, "K32%s", k32[i]); assert(need("PSAPI.DLL", k32[i]) == need("KERNEL32.dll", k)); }
    assert(!find_native("PSAPI.DLL", "NoSuchFunction") && !find_native("KERNEL32.dll", "EnumProcessModules"));
}
static void lookup_trace(void *kernel) {
    unsetenv("W64_SOFT");
    assert(!w64_proc(kernel, "MissingWithoutTrace"));
    setenv("W64_SOFT", "1", 1);
    assert(!w64_proc(kernel, "MissingWithTrace"));
    unsetenv("W64_SOFT");
    assert(F("DSOUND.dll", "#11", uint32_t, void *, void **, void *)(0, 0, 0) == 7 && !find_native("DSOUND.dll", "#4") && !find_native("DSOUND.dll", "#99"));
    const char *fail[] = {"bcrypt.dll!BCryptImportKeyPair", "ncrypt.dll!BCryptEncrypt", "MFPlat.DLL!MFStartup", "MF.dll!MFCreateMediaSession", "Secur32.dll!InitializeSecurityContextA"};
    for (int i = 0; i < 5; i++) assert(miss_answer(fail[i]) >> 31 == 1);
    const char *none[] = {"Secur32.dll!InitSecurityInterfaceW", "Secur32.dll!GetUserNameExW", "KERNEL32.dll!Anything", "WLDAP32.dll!#22"};   /* a pointer or a yes: none */
    for (int i = 0; i < 4; i++) assert(!miss_answer(none[i]));
    assert(!*(const char *)miss_answer("libcef.dll!cef_api_hash") && !miss_answer("libcef.dll!cef_initialize"));
}
static void no_library(void) { LAST = 0; assert(!w64_proc((void *)0xe08, "") && LAST == 126); LAST = 0; assert(!w64_proc((void *)0xe08, "Sleep") && LAST == 126); }
static void modules(void) {
    static struct { w64_mod m; char name[16]; } a = {{0x1000, 0x100}, "a.dll"}, b = {{0x2000, 0x100, 0x10}, "game.exe"}, c = {{0x3000, 0x100}, "c.dll"};
    const w64_mod *all[] = {&a.m, &b.m, &c.m}; for (int i = 0; i < 3; i++) g_mods[i] = all[i]; g_nmods = 3; w64_main = &b.m;
    int (*list)(void *, uint64_t *, uint32_t, uint32_t *) = need("PSAPI.DLL", "EnumProcessModules");
    uint64_t o[5] = {9, 9, 9, 9, 9}, info[3]; uint32_t n = 0;
    assert(list((void *)-1, 0, 0, &n) && n == 24);
    assert(list((void *)-1, o, 16, &n) && n == 24 && o[0] == 0x2000 && o[1] == 0x1000 && o[2] == 9);
    assert(list((void *)-1, o, sizeof o, &n) && n == 24 && o[2] == 0x3000 && o[3] == 9);
    LAST = 0; assert(!list((void *)-1, 0, 8, &n) && LAST == 87);
    assert(F("PSAPI.DLL", "GetModuleInformation", int, void *, uint64_t, uint64_t *, uint32_t)((void *)-1, 0x2000, info, 24) && info[0] == 0x2000 && info[1] == 0x100 && info[2] == 0x2010);
    void *kernel = w64_module("KERNEL32.dll");
    assert(kernel && w64_module("kernel32") == kernel);
    assert(list((void *)-1, o, 31, &n) && n == 32 && o[3] == 9);
    assert(list((void *)-1, o, sizeof o, &n) && n == 32 && o[3] == (uintptr_t)kernel && o[4] == 9);
    assert(F("PSAPI.DLL", "GetModuleInformation", int, void *, uint64_t, uint64_t *, uint32_t)((void *)-1, o[3], info, 24));
    assert(info[0] == o[3] && info[1] == 4096 && !info[2]);
    lookup_trace(kernel);
    g_nmods = 0; w64_main = 0;
}
static int locale_seen;
static int locale_name(uint16_t *name, uint32_t flags, intptr_t param) {
    assert(same(name, u"en-US") && flags == 0x21 && param == 123);
    locale_seen++;
    return 1;
}
static void locales(void) {
    int (*valid)(const uint16_t *) = need("kernel32.dll", "IsValidLocaleName");
    assert(valid(u"EN-us") && valid(u"") && !valid(u"en-US-extra"));
    int (*each)(int (*)(uint16_t *, uint32_t, intptr_t), uint32_t, intptr_t, void *) = need("kernel32.dll", "EnumSystemLocalesEx");
    assert(each(locale_name, 0x20, 123, NULL) && locale_seen == 1);
    assert(each(locale_name, 2, 123, NULL) && locale_seen == 1);
    assert(!each(NULL, 0, 0, NULL) && LAST == 87);
}
static void heap(void) {
    const char *crt = "api-ms-win-crt-heap-l1-1-0.dll";
    uint8_t *p = F(crt, "_calloc_base", void *, uint64_t, uint64_t)(10, 10); for (int i = 0; i < 100; i++) assert(!p[i]);
    p[99] = 5; p = F(crt, "_realloc_base", void *, void *, uint64_t)(p, 5000); assert(p[99] == 5); F(crt, "_free_base", void, void *)(p);
    p = F(crt, "_malloc_base", void *, uint64_t)(0); assert(p); assert(!F(crt, "_realloc_base", void *, void *, uint64_t)(p, 0));
    assert(!F(crt, "_calloc_base", void *, uint64_t, uint64_t)(1ull << 40, 1ull << 40) && F(crt, "_heapchk", int, void)() == -2);
}
static void text(void) {
    const char *crt = "ucrtbase.dll"; char a[70]; uint16_t w[70];
    int (*ia)(int64_t, char *, uint64_t, int) = need(crt, "_i64toa_s"), (*iw)(int64_t, uint16_t *, uint64_t, int) = need(crt, "_i64tow_s");
    int (*ua)(uint64_t, char *, uint64_t, int) = need(crt, "_ui64toa_s"), (*uw)(uint64_t, uint16_t *, uint64_t, int) = need(crt, "_ui64tow_s");
    assert(!ia(INT64_MIN, a, 70, 10) && !strcmp(a, "-9223372036854775808")); assert(!ia(-1, a, 70, 16) && !strcmp(a, "ffffffffffffffff")); assert(!ia(0, a, 2, 10) && !strcmp(a, "0"));
    assert(!ua(~0ull, a, 70, 2) && strlen(a) == 64); assert(!iw(-42, w, 4, 10) && same(w, u"-42")); assert(!uw(~0ull, w, 21, 10) && same(w, u"18446744073709551615"));
    assert(iw(-42, w, 3, 10) == 34 && !w[0]); assert(ia(1, a, 70, 37) == 22 && ia(1, 0, 70, 10) == 22 && ia(1, a, 0, 10) == 22);
    uint16_t s[] = u"aZ-\u00e9z"; assert(same(F(crt, "_wcsupr", uint16_t *, uint16_t *)(s), u"AZ-\u00e9Z"));
    int (*us)(uint16_t *, uint64_t) = need(crt, "_wcsupr_s"); uint16_t q[] = u"abc"; assert(us(q, 3) == 22 && !q[0]); uint16_t r[] = u"abc"; assert(!us(r, 4) && same(r, u"ABC"));
    int (*cmp)(const uint16_t *, const uint16_t *) = need(crt, "_wcsicoll"); assert(!cmp(u"HaLo", u"hAlO") && cmp(u"a", u"B") < 0 && cmp(u"ab", u"a") > 0);
    assert(F(crt, "_isctype_l", int, int, int, void *)('A', 1, 0) && !F(crt, "_isctype_l", int, int, int, void *)('a', 1, 0));
    int64_t t = 0; int (*ct)(char *, uint64_t, const int64_t *) = need(crt, "_ctime64_s"); assert(!ct(a, 26, &t) && strlen(a) == 25 && a[24] == '\n' && ct(a, 25, &t) == 22 && !a[0]); t = -1; assert(ct(a, 26, &t) == 22);
    int (*dc)(double, double) = need(crt, "_dpcomp"); assert(dc(1, 2) == 1 && dc(2, 2) == 2 && dc(3, 2) == 4 && !dc(NAN, 2)); assert(isnan(F(crt, "nan", double, const char *)("")));
    int (*st)(const char *, uint8_t *) = need(crt, "_stat32i64"); uint8_t o[56]; memset(o, 0xee, 56); int64_t size; int32_t times[3]; assert(!st("x", o)); memcpy(&size, o + 24, 8); memcpy(times, o + 32, 12);
    assert(size == 5000000000ll && times[0] == 1700000000 && times[2] == 1700000002 && o[48] == 0xee && st("-", o) == -1);
}
static int scan(int secure, const uint16_t *s, const uint16_t *f, void *a, void *b, void *c, void *d) {
    uint64_t slot[] = {(uint64_t)a, (uint64_t)b, (uint64_t)c, (uint64_t)d};
    return F("ucrtbase.dll", "__stdio_common_vswscanf", int, uint64_t, const uint16_t *, uint64_t, const uint16_t *, void *, char *)(secure, s, ~0ull, f, 0, (char *)slot); }
static void scans(void) {
    int a = 0, b = 0, n = 0; int64_t v = 0; float x = 0; double y = 0; uint16_t w[16]; char c[16]; uint8_t small[2] = {1, 7}; uint32_t u = 0;
    assert(scan(0, u"1920x1080", u"%dx%d", &a, &b, 0, 0) == 2 && a == 1920 && b == 1080);
    assert(scan(0, u"  -7 , 0x1F", u"%d , %i%n", &a, &b, &n, 0) == 2 && a == -7 && b == 31 && n == 11);
    assert(scan(0, u"-9000000000 ffffffff", u"%lld %x", &v, &u, 0, 0) == 2 && v == -9000000000ll && u == 0xffffffff);
    assert(scan(0, u"4000000000 077", u"%u %i", &u, &a, 0, 0) == 2 && u == 4000000000u && a == 63);
    assert(scan(0, u"1.5e1 -.25", u"%f %lf", &x, &y, 0, 0) == 2 && x == 15 && y == -.25);
    assert(scan(0, u"map caf\u00e9 z", u"%ls %s %hc", w, w + 8, c, 0) == 3 && same(w, u"map") && same(w + 8, u"caf\u00e9") && c[0] == 'z');
    assert(scan(0, u"key=some value;", u"%[^=]=%[a-z ]", w, w + 6, 0, 0) == 2 && same(w, u"key") && same(w + 6, u"some value"));
    assert(scan(0, u"12345", u"%2d%*1d%d", &a, &b, 0, 0) == 2 && a == 12 && b == 45); assert(scan(0, u"65", u"%hhu", small, 0, 0, 0) == 1 && small[0] == 65 && small[1] == 7);
    assert(scan(0, u"", u"%d", &a, 0, 0, 0) == -1 && scan(0, u"x", u"%d", &a, 0, 0, 0) == 0 && scan(0, u"5%", u"%d%%", &a, 0, 0, 0) == 1);
    assert(scan(1, u"abc 9", u"%s %d", w, (void *)4, &a, 0) == 2 && same(w, u"abc") && a == 9); w[0] = 1; assert(scan(1, u"abcd", u"%s", w, (void *)4, 0, 0) == 0 && !w[0]);
}
static volatile int calls, inside; static void *stop; static void (*apart)(void *); static volatile int go;
static void tick(void *i, void *a, void *t) { assert(a == (void *)5 && t); inside = 1; usleep(20000); calls++; inside = 0; }
static void job(void *i, void *a, void *w) { if (a) { apart(i); while (!go) usleep(500); calls += 100; } else { usleep(20000); __sync_fetch_and_add(&calls, 1); } }
static void until(int n) { for (int i = 0; i < 4000 && calls < n; i++) usleep(1000); assert(calls >= n); }
static void timers(void) {
    void *(*make)(void *, void *, void *) = need("KERNEL32.dll", "CreateThreadpoolTimer"); void (*set)(void *, const int64_t *, uint32_t, uint32_t) = need("KERNEL32.dll", "SetThreadpoolTimer");
    void (*wait)(void *, int) = need("KERNEL32.dll", "WaitForThreadpoolTimerCallbacks"), (*shut)(void *) = need("KERNEL32.dll", "CloseThreadpoolTimer"); int (*is)(void *) = need("KERNEL32.dll", "IsThreadpoolTimerSet");
    void *t = make(tick, (void *)5, 0); int64_t soon = -10000, late = -36000000000ll, now = 0, past = 1; assert(t && !is(t)); wait(t, 0);
    set(t, &late, 0, 0); assert(is(t)); usleep(30000); assert(!calls); set(t, &soon, 0, 0); until(1); wait(t, 0); assert(calls == 1 && !is(t));   /* a new time replaces the old, also a far one */
    set(t, &past, 0, 0); until(2); wait(t, 0); set(t, &now, 5, 0); until(5); assert(is(t)); set(t, 0, 0, 0); wait(t, 1); int k = calls; assert(!inside && !is(t)); usleep(60000); assert(calls == k);
    set(t, &now, 1, 0); until(k + 1); wait(t, 1); shut(t); k = calls; usleep(60000); assert(calls == k && !inside);
    LAST = 0; assert(!make(0, 0, 0) && LAST == 87); calls = 0;
}
static void work(void) {
    void *(*make)(void *, void *, void *) = need("KERNEL32.dll", "CreateThreadpoolWork"); void (*give)(void *) = need("KERNEL32.dll", "SubmitThreadpoolWork"), (*wait)(void *, int) = need("KERNEL32.dll", "WaitForThreadpoolWorkCallbacks");
    apart = need("KERNEL32.dll", "DisassociateCurrentThreadFromCallback"); void *w = make(job, 0, 0); wait(w, 0);
    for (int i = 0; i < 8; i++) give(w); wait(w, 0); assert(calls == 8);
    void *z = make(job, (void *)1, 0); give(z); wait(z, 0); assert(calls == 8); go = 1; until(108);   /* a callback that stands apart is not waited for */
    threads_fail = 1; give(w); wait(w, 0); threads_fail = 0;
}
__thread char *a64_va;   /* a game's further arguments, 8 bytes each */
static int (*scan_)(const char *, const char *, ...);
#define scan(s, ...) scan__(s, __VA_ARGS__, 0, 0, 0, 0, 0, 0)
#define scan__(s, f, a, b, c, d, e, g, ...) (a64_va = (char *)(uint64_t[]){(uint64_t)(a), (uint64_t)(b), (uint64_t)(c), (uint64_t)(d), (uint64_t)(e), (uint64_t)(g)}, scan_(s, f))
static void compiler(void) {   /* what d3dcompiler_47.dll asks for */
    int (*ascii)(int) = need("msvcrt.dll", "__isascii"); assert(ascii(0) && ascii('a') && ascii(127) && !ascii(128) && !ascii(-1));
    scan_ = need("msvcrt.dll", "sscanf_s"); int i = 0; uint32_t u = 0; float x = 0; char t[8], c = 0, d = 0; int64_t big = 0;
    assert(scan("ps_5_0", "%2c_%d_%u", t, 8, &i, &u) == 3 && !memcmp(t, "ps", 2) && i == 5 && u == 0); assert(scan("0x1f 2.5 z", "%x %f %c", &u, &x, &c, 1) == 3 && u == 31 && x == 2.5f && c == 'z');
    assert(scan("name: 7", "%[^:]: %ld", t, 8, &i) == 2 && !strcmp(t, "name") && i == 7); assert(scan("9000000000", "%I64d", &big) == 1 && big == 9000000000ll);
    i = 1; memset(t, 'x', 8); assert(scan("3 elevenchars 4", "%d %s %*d", &i, t, 8) == 1 && i == 3 && !*t);   /* does not fit: the scan ends there */
    assert(scan("sevench", "%s", t, 8) == 1 && !strcmp(t, "sevench") && scan("", "%d", &i) == -1 && scan("q", "%d", &i) == 0 && scan("50% a", "%d%% %c", &i, &d, 1) == 2 && i == 50 && d == 'a');
    int (*split)(const uint16_t *, uint16_t *, uint64_t, uint16_t *, uint64_t, uint16_t *, uint64_t, uint16_t *, uint64_t) = need("msvcrt.dll", "_wsplitpath_s"), (*join)(uint16_t *, uint64_t, const uint16_t *, const uint16_t *, const uint16_t *, const uint16_t *) = need("msvcrt.dll", "_wmakepath_s");
    uint16_t dr[3], di[20], fn[20], ex[8], o[40]; assert(!split(u"C:\\a.b\\file.tar.gz", dr, 3, di, 20, fn, 20, ex, 8) && same(dr, u"C:") && same(di, u"\\a.b\\") && same(fn, u"file.tar") && same(ex, u".gz"));
    assert(!join(o, 40, dr, di, fn, ex) && same(o, u"C:\\a.b\\file.tar.gz") && !join(o, 40, 0, u"x", u"y", u"z") && same(o, u"x\\y.z") && join(o, 4, 0, u"x", u"y", u"z") == 34 && !*o);
    assert(!split(u"a.b/plain", 0, 0, di, 20, fn, 20, ex, 8) && same(di, u"a.b/") && same(fn, u"plain") && !*ex); assert(split(u"d/longname", 0, 0, 0, 0, fn, 4, 0, 0) == 34 && !*fn && split(0, dr, 3, 0, 0, 0, 0, 0, 0) == 22);
}
static void answers(void) {
    char *e = F("KERNEL32.dll", "GetEnvironmentStrings", char *, void)(); assert(!memcmp(e, "A=1\0PATH=C:\\x\0", 15)); assert(F("KERNEL32.dll", "FreeEnvironmentStringsA", int, char *)(e));
    uint16_t o[8] = {0}, w[60]; int (*ty)(uint32_t, uint32_t, const char *, int, uint16_t *) = need("KERNEL32.dll", "GetStringTypeA"); assert(ty(0, 1, "ab\xe9", -1, o) && o[0] == 'b' && o[2] == 0xea && o[3] == 1 && !o[4]); LAST = 0; assert(!ty(0, 1, "a", 0, o) && LAST == 87);
    char g[8]; int (*ga)(int, uint32_t, char *, int, uint16_t) = need("KERNEL32.dll", "GetGeoInfoA"); assert(ga(244, 4, 0, 0, 0) == 3 && ga(244, 4, g, 8, 0) == 3 && !strcmp(g, "US"));
    LAST = 0; assert(!ga(244, 4, g, 2, 0) && LAST == 122); assert(!ga(1, 4, g, 8, 0) && LAST == 87); assert(F("KERNEL32.dll", "GetGeoInfoW", int, int, uint32_t, uint16_t *, int, uint16_t)(244, 5, w, 8, 0) == 4 && same(w, u"USA"));
    uint32_t i = 9; uint32_t (*cw)(uint32_t, uint32_t, uint32_t, void **, uint32_t *) = need("ole32.dll", "CoWaitForMultipleHandles"); void *h[2] = {o, o};
    wait_answer = 1; assert(!cw(0, 5, 2, h, &i) && i == 1); wait_answer = 0x102; assert(cw(0, 5, 2, h, &i) == 0x80010115u); wait_answer = ~0u; assert(cw(0, 5, 2, h, &i) == 0x80070006u && cw(0, 5, 0, h, &i) == 0x80010118u);
}
static void addresses(void) {
    int (*in)(const uint16_t *, int, void *, uint8_t *, int *) = need("WS2_32.dll", "WSAStringToAddressW"), (*out)(const uint8_t *, uint32_t, void *, uint16_t *, uint32_t *) = need("WS2_32.dll", "WSAAddressToStringW");
    struct { int family; const uint16_t *text; int size; } ok[] = {{2, u"192.168.1.9", 16}, {2, u"10.0.0.1:3074", 16}, {23, u"fe80::1%4", 28}, {23, u"[::1]:80", 28}};
    for (int i = 0; i < 4; i++) { uint8_t a[32]; int n = 32; uint16_t w[64]; uint32_t k = 64; assert(!in(ok[i].text, ok[i].family, 0, a, &n) && n == ok[i].size && !out(a, n, 0, w, &k) && same(w, ok[i].text) && !w[k - 1]); if (i == 1) assert(a[0] == 2 && a[2] == 12 && a[3] == 2 && a[4] == 10); }
    const uint16_t *bad[] = {u"", u"1.2.3", u"1.2.3.4:", u"1.2.3.4:70000", u"name"}; uint8_t a[32]; for (int i = 0; i < 5; i++) { int n = 32; LAST = 0; assert(in(bad[i], 2, 0, a, &n) == -1 && LAST == 10022); }
    int n = 4; assert(in(u"1.2.3.4", 2, 0, a, &n) == -1 && n == 16 && LAST == 10014); n = 32; in(u"1.2.3.4", 2, 0, a, &n); uint32_t k = 3; uint16_t w[3]; assert(out(a, 16, 0, w, &k) == -1 && k == 8 && LAST == 10014);
}
static void converter(void) {
    typedef struct { uint16_t tag, channels; uint32_t rate, per_second; uint16_t align, bits, extra; } wave; typedef struct { uint32_t size, status; uint64_t user; void *src; uint32_t src_n, src_used; uint64_t u1; void *dst; uint32_t dst_n, dst_used; uint64_t u2; uint32_t more[15]; } head;
    int (*suggest)(void *, void *, void *, uint32_t, uint32_t) = need("MSACM32.dll", "acmFormatSuggest"), (*open)(void **, void *, wave *, wave *, void *, uint64_t, uint64_t, uint32_t) = need("MSACM32.dll", "acmStreamOpen"),
        (*size)(void *, uint32_t, uint32_t *, uint32_t) = need("MSACM32.dll", "acmStreamSize"), (*ready)(void *, head *, uint32_t) = need("MSACM32.dll", "acmStreamPrepareHeader"), (*convert)(void *, head *, uint32_t) = need("MSACM32.dll", "acmStreamConvert"),
        (*unready)(void *, head *, uint32_t) = need("MSACM32.dll", "acmStreamUnprepareHeader"), (*close)(void *, uint32_t) = need("MSACM32.dll", "acmStreamClose");
    wave a = {1, 1, 22050, 44100, 2, 16}, b = {1, 2, 44100}, c = {1, 1, 22050, 22050, 1, 8}, adpcm = {2, 1, 22050, 11155, 512, 4}; void *h = &a; uint32_t n;
    assert(!suggest(0, &a, &b, 18, 0x60000) && b.bits == 16 && b.align == 4 && b.per_second == 176400); assert(suggest(0, &adpcm, &b, 18, 0) == 512 && suggest(0, &a, &b, 8, 0) == 11);
    assert(open(&h, 0, &adpcm, &b, 0, 0, 0, 0) == 512 && !h && !open(0, 0, &a, &b, 0, 0, 0, 1) && convert(0, 0, 0) == 5);
    /* a rising line at twice the rate, in stereo: in one piece and in two, the same */
    int16_t in[100], one[400] = {0}, two[400] = {0}; for (int i = 0; i < 100; i++) in[i] = (int16_t)(i * 100); assert(!open(&h, 0, &a, &b, 0, 0, 0, 0) && !size(h, 200, &n, 0) && n == 800 && !size(h, 800, &n, 1) && n == 200 && size(h, 1, &n, 0) == 512);
    head x = {sizeof x, 0, 0, in, 200, 0, 0, one, 800}; assert(convert(h, &x, 0) == 514 && !ready(h, &x, 0) && !convert(h, &x, 0) && x.status & 0x10000 && x.src_used == 200 && x.dst_used == 800);
    for (int i = 2; i < 200; i++) assert(one[2 * i] == (i - 2) * 50 && one[2 * i + 1] == one[2 * i]);
    head y = {sizeof y, 0, 0, in, 74, 0, 0, two, 800}; assert(!ready(h, &y, 0) && !convert(h, &y, 0x10) && y.src_used == 74 && y.dst_used == 296); y.src = in + 37; y.src_n = 126; y.dst = two + 148; assert(!convert(h, &y, 0) && y.dst_used == 504 && !memcmp(one, two, 800));
    memset(two, 0, 800); y.src = in; y.src_n = 200; y.dst = two; y.dst_n = 100; assert(!convert(h, &y, 0x10) && y.dst_used == 100 && y.src_used == 24 && !two[50]);   /* a small room: the rest is left */
    y.src = in + 12; y.src_n = 176; y.dst = two + 50; y.dst_n = 700; assert(!convert(h, &y, 0) && y.dst_used == 700 && !memcmp(one, two, 800)); assert(!unready(h, &y, 0) && unready(h, &y, 0) == 514 && !close(h, 0));
    /* 8 bits: exact both ways */
    uint8_t s8[256], back[256]; int16_t s16[256]; for (int i = 0; i < 256; i++) s8[i] = (uint8_t)i; head up = {sizeof up, 0, 0, s8, 256, 0, 0, s16, 512}, down = {sizeof down, 0, 0, s16, 512, 0, 0, back, 256};
    assert(!open(&h, 0, &c, &a, 0, 0, 0, 0) && !ready(h, &up, 0) && !convert(h, &up, 0) && s16[0] == -32768 && s16[128] == 0 && s16[255] == 32512 && !close(h, 0)); assert(!open(&h, 0, &a, &c, 0, 0, 0, 0) && !ready(h, &down, 0) && !convert(h, &down, 0) && !memcmp(s8, back, 256) && !close(h, 0));
}
const char *w64_pgetenv(const char *n) { return !strcasecmp(n, "TEMP") ? "C:\\t" : 0; }
W64(msvcrt, malloc, void *, uint64_t n) { return malloc(n); }
static void small_texts(void) {
    uint16_t w[12]; int (*itow)(int, uint16_t *, uint64_t, int) = need("ucrtbase.dll", "_itow_s"); assert(!itow(-2147483647 - 1, w, 12, 10) && same(w, u"-2147483648") && !itow(-1, w, 12, 16) && same(w, u"ffffffff") && itow(100, w, 3, 10) == 34 && !w[0] && itow(1, 0, 3, 10) == 22);
    char *v = (char *)1; uint64_t n = 9; int (*dup)(char **, uint64_t *, const char *) = need("ucrtbase.dll", "_dupenv_s"); assert(!dup(&v, &n, "temp") && n == 5 && !strcmp(v, "C:\\t")); free(v); assert(!dup(&v, &n, "none") && !v && !n && dup(0, 0, "temp") == 22); assert(!F("ucrtbase.dll", "_set_FMA3_enable", int, int)(1));
}
static uint64_t event_made = 0x700; W64(KERNEL32, CreateEventW, uint64_t, void *s, int m, int i, const void *n) { return event_made; }
static int copied; W64(KERNEL32, CopyFileW, int, const uint16_t *a, const uint16_t *b, int no) { copied = no + 1; if (*a == '?') { LAST = 2; return 0; } return 1; }
static void jobs(void) {
    const char *k = "KERNEL32.dll"; void *me = (void *)-1; int in = 9; uint8_t b[144] = {0}; uint32_t n = 0, f = 0x2000;
    int (*is)(void *, void *, int *) = need(k, "IsProcessInJob"), (*set)(void *, int, const void *, uint32_t) = need(k, "SetInformationJobObject"), (*get)(void *, int, void *, uint32_t, uint32_t *) = need(k, "QueryInformationJobObject"), (*put)(void *, void *) = need(k, "AssignProcessToJobObject");
    assert(is(me, 0, &in) && !in); LAST = 0; assert(!get(0, 9, b, 144, &n) && LAST == 5);   /* in none yet */
    void *j = F(k, "CreateJobObjectW", void *, void *, const uint16_t *)(0, 0); assert(j == (void *)0x700 && is(me, j, &in) && !in);
    memcpy(b + 16, &f, 4); assert(set(j, 9, b, 144)); memset(b, 0, 144); assert(get(j, 9, b, 144, &n) && n == 144 && !memcmp(b + 16, &f, 4));
    f = 0x100; memcpy(b + 16, &f, 4); LAST = 0; assert(!set(j, 9, b, 144) && LAST == 50); LAST = 0; assert(!set(j, 9, b, 100) && LAST == 24);   /* a memory limit is not promised */
    LAST = 0; assert(!put(j, (void *)0x1234) && LAST == 6 && !put((void *)0x999, me)); assert(put(j, me) && is(me, j, &in) && in && is(me, 0, &in) && in);
    uint64_t list[2]; assert(get(j, 3, list, 16, 0) && ((uint32_t *)list)[1] == 1 && list[1] == (uint64_t)getpid()); LAST = 0; assert(!get(j, 3, list, 8, 0) && LAST == 234);
    assert(F(k, "CreateJobObjectW", void *, void *, const uint16_t *)(0, 0) == j && is(me, j, &in) && !in);   /* the number of a closed one: a new job */
}
static void times(void) {
    const char *k = "KERNEL32.dll"; uint64_t a, b, c, d; int (*clock)(uint64_t *) = need(k, "QueryUnbiasedInterruptTime"), (*mine)(void *, uint64_t *) = need(k, "QueryProcessCycleTime");
    assert(clock(&a) && mine((void *)-1, &c)); for (volatile int i = 0; i < 20000000; i++) {} usleep(20000); assert(clock(&b) && b - a >= 200000 && b - a < 50000000 && mine((void *)-1, &d) && d > c);
    int (*idle)(uint32_t *, uint64_t *) = need(k, "QueryIdleProcessorCycleTime"); uint32_t n = 0; assert(idle(&n, 0) && n >= 8 && n % 8 == 0 && n < 8 * 256); uint64_t all[256] = {0}, any = 0; uint32_t small = 1;
    LAST = 0; assert(!idle(&small, all) && LAST == 122 && small == n && idle(&n, all)); for (uint32_t i = 0; i < n / 8; i++) any |= all[i]; assert(any);
}
static void files_and_text(void) {
    locales();
    const char *(*filename)(const char *) = need("SHLWAPI.dll", "PathFindFileNameA");
    const char path[] = "C:\\Game/bin\\game.exe", drive[] = "D:file", folder[] = "a\\\\b\\", empty[] = "";
    assert(filename(path) == path + 12 && !strcmp(path + 12, "game.exe"));
    assert(filename(drive) == drive + 2 && filename(drive + 2) == drive + 2);
    assert(filename(folder) == folder + 3 && filename(empty) == empty && !filename(NULL));
    const uint16_t *(*filenameW)(const uint16_t *) = need("SHLWAPI.dll", "PathFindFileNameW");
    const uint16_t unc[] = u"\\\\server\\share\\file";
    assert(filenameW(unc) == unc + 15 && !filenameW(NULL));
    uint32_t (*copy)(const uint16_t *, const uint16_t *, const void *) = need("KERNEL32.dll", "CopyFile2"); struct { uint32_t size, flags; int *cancel; void *f, *a; } how = {32, 1}; int stop = 1;
    assert(!copy(u"a", u"b", 0) && copied == 1 && !copy(u"a", u"b", &how) && copied == 2 && copy(u"?", u"b", 0) == 0x80070002u); how.cancel = &stop; assert(copy(u"a", u"b", &how) == 0x800704d3u);
    int (*ext)(uint16_t *, const uint16_t *) = need("SHLWAPI.dll", "PathRenameExtensionW"); uint16_t p[260] = u"C:\\a.b\\file", q[260] = u"x.tar.gz"; assert(ext(p, u".txt") && same(p, u"C:\\a.b\\file.txt") && ext(q, u"") && same(q, u"x.tar"));
    for (int i = 0; i < 258; i++) q[i] = 'x'; q[258] = 0; assert(!ext(q, u".txt") && !q[258]);
    const uint16_t *(*ip)(int, const void *, uint16_t *, uint64_t) = need("WS2_32.dll", "InetNtopW"); uint8_t v4[4] = {127, 0, 0, 1}, v6[16] = {[15] = 1}; uint16_t w[46]; assert(ip(2, v4, w, 46) == w && same(w, u"127.0.0.1") && ip(23, v6, w, 46) && same(w, u"::1"));
    LAST = 0; assert(!ip(2, v4, w, 9) && LAST == 87 && !ip(10, v4, w, 46) && LAST == 10047);
    int32_t (*num)(const char *, char **, int, void *) = need("ucrtbase.dll", "_strtol_l"); char *e; assert(num("-12x", &e, 10, 0) == -12 && *e == 'x' && num("99999999999", 0, 10, 0) == INT32_MAX);
    assert(!F("DSOUND.dll", "#8", uint32_t, void *, void *)((void *)1, 0)); void *o = &o; assert(F("DSOUND.dll", "#12", uint32_t, void *, void **, void *)(0, &o, 0) == 0x88780078u && !o);
    LAST = 0; assert(!F("ADVAPI32.dll", "CryptEncrypt", int, void *)(0) && LAST == 0x80090008u && F("Secur32.dll", "CompleteAuthToken", uint32_t, void *, void *)(0, 0) == 0x80090302u);
}
int main(void) { pthread_key_create(&g_key, 0); pthread_setspecific(g_key, teb); names(); no_library(); modules(); heap(); text(); scans(); timers(); work(); answers(); compiler(); addresses(); converter(); small_texts(); jobs(); times(); files_and_text(); puts("passed"); return 0; }
