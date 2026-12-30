/* Windows functions that large games' engines and online libraries import: the C runtime's own heap and wide text,
   thread-pool timers, the list of loaded modules, regions, and stored passwords. Where a Mac or an iPhone has no such
   thing the call fails with the Windows code for that. tests/ios/test_engines64.py runs this file by itself. */
#include "disk_memory.h"
#include "w64.h"
#include <arpa/inet.h>
#include <ctype.h>
#include <errno.h>
#include <mach/mach.h>
#include <math.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#define K(n, r, ...) W64(KERNEL32, n, r, __VA_ARGS__)
#define C(n, r, ...) W64(msvcrt, n, r, __VA_ARGS__)
typedef uint16_t u16;
const char *w64_pgetenv(const char *); void *w64_native_fn(const char *, const char *); uint64_t w64_thread(void *, void *, uint32_t *, uint64_t);
static void err(uint32_t e) { *(uint32_t *)(w64_teb() + 0x68) = e; }
#define FAILS(d, n, e, v) W64(d, n, uint64_t, void) { err(e); return v; }
static size_t wlen(const u16 *s) { size_t n = 0; while (s[n]) n++; return n; }

/* The same English locale as GetUserDefaultLocaleName, and its neutral parent. */
static const u16 english[][6] = {u"en", u"en-US"};
K(IsValidLocaleName, int, const u16 *name) {
    if (!name || !*name) return 1;  /* user default or invariant */
    for (int i = 0; i < 2; i++) {
        int j = 0;
        while (english[i][j] && name[j] < 128 && tolower(name[j]) == tolower(english[i][j])) j++;
        if (!english[i][j] && !name[j]) return 1;
    }
    return 0;
}
K(EnumSystemLocalesEx, int, WINAPI64 int (*visit)(u16 *, uint32_t, intptr_t), uint32_t flags, intptr_t param, void *reserved) {
    if (!visit || reserved) { err(87); return 0; }
    if (flags & ~0x3fu) { err(1004); return 0; }
    if ((flags & 15) && !(flags & 1)) return 1;  /* no supplemental, alternate or replacement locales */
    for (int i = 0; i < 2; i++) {
        uint32_t kind = i ? 0x20 : 0x10;
        if ((flags & 0x30) && !(flags & kind)) continue;
        u16 name[6]; memcpy(name, english[i], sizeof name);
        if (!GCALL(int, visit, 3, name, 1u | kind, param)) break;
    }
    return 1;
}

/* ---- the C runtime's heap under its other names (msvcp140, vcruntime140). Zeroed, as malloc is (natives.c) */
C(_malloc_base, void *, uint64_t n) { return w64_alloc(n, 1); }
C(_calloc_base, void *, uint64_t a, uint64_t b) { uint64_t n; return __builtin_mul_overflow(a, b, &n) ? 0 : w64_alloc(n, 1); }
C(_realloc_base, void *, void *p, uint64_t n) { if (p && !n) { free(p); return 0; } return w64_realloc(p, n ? n : 1); }
C(_free_base, void, void *p) { free(p); }
C(_heapchk, int, void) { return -2; }   /* _HEAPOK */

/* ---- what Microsoft's shader compiler (d3dcompiler_47.dll) reads its source with */
C(__isascii, int, int c) { return (unsigned)c < 128; }
/* sscanf where each %s, %c and %[ has the size of its room after it. Text that does not fit ends the scan, with its room empty */
C(sscanf_s, int, const char *s, const char *f, ...) {
    if (!s || !f) { errno = 22; return -1; }
    struct { char *to, *made; uint32_t room; int text; } v[12]; void *p[12] = {0}; char g[512]; int k = 0, n = 0, bad = 0; size_t most = strlen(s) + 2; __builtin_ms_va_list a; __builtin_ms_va_start(a, f);
    for (int i = 0; f[i] && !bad; i++) {
        if (k > 480) { bad = 1; break; }
        g[k++] = f[i]; if (f[i] != '%') continue;
        if (f[i + 1] == '%') { g[k++] = f[++i]; continue; }
        int star = 0, wide = 0; size_t w = 0; if (f[i + 1] == '*') { star = 1; g[k++] = f[++i]; }
        while (isdigit((uint8_t)f[i + 1]) && k < 480) { w = w * 10 + (size_t)(f[i + 1] - '0'); g[k++] = f[++i]; }
        if (f[i + 1] == 'I' && f[i + 2] == '6' && f[i + 3] == '4') { g[k++] = 'l'; g[k++] = 'l'; i += 3; }
        else if (f[i + 1] == 'l' && f[i + 2] == 'l') { g[k++] = 'l'; g[k++] = 'l'; i += 2; }
        else if (f[i + 1] == 'l' && f[i + 2] && strchr("diuxXon", f[i + 2])) i++;     /* 32 bits on Windows */
        else if (f[i + 1] == 'l' && f[i + 2] && strchr("sc[", f[i + 2])) wide = 1;
        else while (f[i + 1] && strchr("hlLw", f[i + 1])) { wide |= f[i + 1] == 'w'; g[k++] = f[++i]; }
        char c = f[++i]; if (!c || wide || c == 'S' || c == 'C') { bad = 1; break; }
        g[k++] = c; int text = c == 's' || c == 'c' || c == '[';
        if (c == '[') { if (f[i + 1] == '^') g[k++] = f[++i]; if (f[i + 1] == ']') g[k++] = f[++i]; while (f[i + 1] && k < 500) if ((g[k++] = f[++i]) == ']') break; }
        if (star) continue;
        if (n == 12) { bad = 1; break; }
        v[n].text = text; v[n].made = 0; p[n] = v[n].to = __builtin_ms_va_arg(a, char *);
        if (text) { v[n].room = __builtin_ms_va_arg(a, uint32_t); if (c == 'c') { v[n].text = 2; w = w ? w : 1; } if (w > 100000) { bad = 1; break; } p[n] = v[n].made = calloc(1, (w > most ? w : most) + 1); if (c == 'c') v[n].text = (int)w + 1; }
        n++;
    }
    __builtin_ms_va_end(a); g[k] = 0;
    int r = -1; if (bad) { fprintf(stderr, "w64: sscanf_s cannot read \"%.60s\"\n", f); errno = 22; }
    else r = sscanf(s, g, p[0], p[1], p[2], p[3], p[4], p[5], p[6], p[7], p[8], p[9], p[10], p[11]);
    for (int i = 0; i < n; i++) if (v[i].text && v[i].made) {
        if (i < r) { size_t z = v[i].text > 1 ? (size_t)v[i].text - 1 : strlen(v[i].made) + 1;
            if (z <= v[i].room) memcpy(v[i].to, v[i].made, z); else { if (v[i].room) *v[i].to = 0; r = i; } }
        free(v[i].made); }
    return r; }
/* a wide path's drive, folder, name and extension, each optional; and a path made of them */
C(_wsplitpath_s, int, const u16 *p, u16 *dr, uint64_t ndr, u16 *di, uint64_t ndi, u16 *fn, uint64_t nfn, u16 *ex, uint64_t nex) {
    u16 *o[4] = {dr, di, fn, ex}; uint64_t n[4] = {ndr, ndi, nfn, nex}; int r = p ? 0 : 22; for (int i = 0; i < 4; i++) if (!o[i] != !n[i]) r = 22;
    if (!r) { const u16 *q = p[0] && p[1] == ':' ? p + 2 : p, *name = q, *dot = 0; for (const u16 *c = q; *c; c++) if (*c == '\\' || *c == '/') { name = c + 1; dot = 0; } else if (*c == '.') dot = c;
        const u16 *end = p + wlen(p), *at[5] = {p, q, name, dot ? dot : end, end};
        for (int i = 0; i < 4; i++) if (o[i]) { uint64_t z = (uint64_t)(at[i + 1] - at[i]); if (z >= n[i]) { r = 34; break; } memcpy(o[i], at[i], z * 2); o[i][z] = 0; } }
    if (r) { for (int i = 0; i < 4; i++) if (o[i] && n[i]) *o[i] = 0; errno = r; }
    return r; }
C(_wmakepath_s, int, u16 *o, uint64_t n, const u16 *dr, const u16 *di, const u16 *fn, const u16 *ex) {
    if (!o || !n) return errno = 22;
    uint64_t k = 0; int full = 0;
    #define ADD(c) do { if (k + 1 < n) o[k++] = (u16)(c); else full = 1; } while (0)
    if (dr && *dr) { ADD(*dr); ADD(':'); }
    if (di && *di) { u16 last = 0; for (; *di; di++) ADD(last = *di); if (last != '\\' && last != '/') ADD('\\'); }
    if (fn) for (; *fn; fn++) ADD(*fn);
    if (ex && *ex) { if (*ex != '.') ADD('.'); for (; *ex; ex++) ADD(*ex); }
    #undef ADD
    o[full ? 0 : k] = 0; return full ? errno = 34 : 0; }

/* ---- numbers to text */
static int digits(uint64_t v, int neg, char *t, int r) {   /* the text, last character first */
    int k = 0; do { int d = (int)(v % (unsigned)r); t[k++] = (char)(d < 10 ? '0' + d : 'a' + d - 10); v /= (unsigned)r; } while (v);
    if (neg) t[k++] = '-'; return k; }
#define TO_TEXT(name, T, S, neg) C(name, int, S v, T *o, uint64_t n, int r) { char t[72]; if (!o || !n) return errno = 22; o[0] = 0; if (r < 2 || r > 36) return errno = 22; \
    int m = (neg), k = digits(m ? 0 - (uint64_t)v : (uint64_t)v, m, t, r); if ((uint64_t)k >= n) return errno = 34; for (int i = 0; i < k; i++) o[i] = (T)t[k - 1 - i]; o[k] = 0; return 0; }
TO_TEXT(_i64toa_s, char, int64_t, r == 10 && v < 0) TO_TEXT(_ui64toa_s, char, uint64_t, 0)
TO_TEXT(_i64tow_s, u16, int64_t, r == 10 && v < 0) TO_TEXT(_ui64tow_s, u16, uint64_t, 0)
C(_itow_s, int, int32_t v, u16 *o, uint64_t n, int r) { return r == 10 ? w_msvcrt__i64tow_s(v, o, n, r) : w_msvcrt__ui64tow_s((uint32_t)v, o, n, r); }
C(_ltow_s, int, int32_t v, u16 *o, uint64_t n, int r) { return w_msvcrt__itow_s(v, o, n, r); }
/* a copy of a variable, which the program frees */
C(_dupenv_s, int, char **o, uint64_t *n, const char *name) {
    if (!o || !name) return errno = 22; *o = 0; if (n) *n = 0; const char *v = w64_pgetenv(name); if (!v) return 0; uint64_t k = strlen(v) + 1; char *c = ((WINAPI64 void *(*)(uint64_t))w64_native_fn("msvcrt.dll", "malloc"))(k); if (!c) return errno = 12; memcpy(c, v, k); *o = c; if (n) *n = k; return 0; }
C(_set_FMA3_enable, int, int on) { return 0; }   /* the processor that programs see has no FMA3 (cpuid) */

/* ---- wide text, in the C locale: only a-z change case */
static u16 up(u16 c) { return c >= 'a' && c <= 'z' ? c - 32 : c; }
static u16 low(u16 c) { return c >= 'A' && c <= 'Z' ? c + 32 : c; }
C(_wcsupr, u16 *, u16 *s) { for (u16 *p = s; p && *p; p++) *p = up(*p); return s; }
C(_wcsupr_s, int, u16 *s, uint64_t n) {
    if (!s) return errno = 22;
    uint64_t k = 0; while (k < n && s[k]) k++;
    if (k == n) { if (n) s[0] = 0; return errno = 22; }   /* no end within the buffer */
    for (uint64_t i = 0; i < k; i++) s[i] = up(s[i]); return 0; }
C(_wcsicoll, int, const u16 *a, const u16 *b) { for (;; a++, b++) { u16 x = low(*a), y = low(*b); if (x != y) return x < y ? -1 : 1; if (!x) return 0; } }
C(_isctype_l, int, int c, int m, void *l) { static WINAPI64 int (*f)(int, int); if (!f) f = w64_native_fn("msvcrt.dll", "_isctype"); return f ? f(c, m) : 0; }
C(_ctime64_s, int, char *o, uint64_t n, const int64_t *t) { if (!o || !n) return errno = 22; o[0] = 0; char b[64]; if (n < 26 || !t || *t < 0) return errno = 22; time_t x = *t; if (!ctime_r(&x, b)) return errno = 22; snprintf(o, n, "%s", b); return 0; }
C(nan, double, const char *s) { return NAN; }
C(_dpcomp, int, double a, double b) { return a < b ? 1 : a == b ? 2 : a > b ? 4 : 0; }   /* _FP_LT, _FP_EQ, _FP_GT; 0 when not ordered */
/* 32-bit times, 64-bit size */
C(_stat32i64, int, const char *p, uint8_t *o) {
    static WINAPI64 int (*f)(const char *, uint8_t *); if (!f) f = w64_native_fn("msvcrt.dll", "_stat64");
    uint8_t b[64] = {0}; if (!f || f(p, b)) return -1;
    memcpy(o, b, 32); for (int i = 0; i < 3; i++) memcpy(o + 32 + 4 * i, b + 32 + 8 * i, 4); memset(o + 44, 0, 4); return 0; }

/* swscanf. A wide format's s, c and [ are wide; h makes them narrow, and l or w wide again. */
static int in_set(const u16 *a, const u16 *e, u16 c) {   /* the characters between [ or [^ and ] */
    for (const u16 *p = a; p < e; p++) { if (p + 2 < e && p[1] == '-') { if (c >= p[0] && c <= p[2]) return 1; p += 2; } else if (*p == c) return 1; } return 0; }
static int number(const u16 *s, const u16 *e, char *t, int cap, int width, int base, int real) {   /* the number at s as text: how many characters */
    int n = 0, max = width && width < cap - 1 ? width : cap - 1, got = 0;
#define AT_(i) (s + (i) < e && (i) < max && s[i] < 128 ? (char)s[i] : 0)
    if (AT_(n) == '+' || AT_(n) == '-') n++;
    if (real) {
        int i = 0; const char *word[] = {"infinity", "inf", "nan"};
        for (; i < 3; i++) { int k = 0; while (word[i][k] && tolower(AT_(n + k)) == word[i][k]) k++; if (!word[i][k]) { n += k; got = 1; break; } }
        if (i == 3) {
            int hex = AT_(n) == '0' && tolower(AT_(n + 1)) == 'x'; if (hex) n += 2;
#define DIGIT(c) (hex ? isxdigit((uint8_t)(c)) : isdigit((uint8_t)(c)))
            while (DIGIT(AT_(n))) n++, got = 1; if (AT_(n) == '.') { n++; while (DIGIT(AT_(n))) n++, got = 1; }
            if (got && tolower(AT_(n)) == (hex ? 'p' : 'e')) { int k = n + 1; if (AT_(k) == '+' || AT_(k) == '-') k++; if (isdigit((uint8_t)AT_(k))) { while (isdigit((uint8_t)AT_(k))) k++; n = k; } }
        }
    } else {
        if ((base == 0 || base == 16) && AT_(n) == '0' && tolower(AT_(n + 1)) == 'x' && isxdigit((uint8_t)AT_(n + 2))) { n += 2; base = 16; }
        else if (base == 0) base = AT_(n) == '0' ? 8 : 10;
        for (;; n++, got = 1) { int c = tolower(AT_(n)), d = isdigit(c) ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : 99; if (d >= base) break; }
    }
    if (!got) return 0;
    for (int i = 0; i < n; i++) t[i] = (char)s[i]; t[n] = 0; return n;
}
static int wspace(u16 c) { return c < 128 && isspace(c); }
static int wscan(const u16 *s, uint64_t count, const u16 *f, int secure, __builtin_ms_va_list a) {
    const u16 *from = s, *e = s; while ((uint64_t)(e - s) < count && *e) e++;
    int done = 0, tried = 0;
    for (; *f; f++) {
        if (wspace(*f)) { while (s < e && wspace(*s)) s++; continue; }
        if (*f != '%' || f[1] == '%') { if (*f == '%') { f++; while (s < e && wspace(*s)) s++; } if (s == e) return done || tried ? done : -1; if (*s != *f) return done; s++; continue; }
        f++; int star = *f == '*', width = 0, size = 4, wide = 1; if (star) f++;
        while (*f >= '0' && *f <= '9') width = width * 10 + (*f++ - '0');
        if (*f == 'I' && f[1] == '6' && f[2] == '4') size = 8, f += 3; else if (*f == 'I' && f[1] == '3' && f[2] == '2') f += 3; else if (*f == 'I') size = 8, f++;
        else if (*f == 'h') { f++; size = 2; wide = 0; if (*f == 'h') size = 1, f++; }
        else if (*f == 'l') { f++; if (*f == 'l') size = 8, f++; else size = -4; } else if (*f == 'w') f++; else if (*f == 'L') f++, size = -4;
        else if (*f == 'j' || *f == 'z' || *f == 't') f++, size = 8;
        u16 k = *f; if (!k) return done; if (k == 'S' || k == 'C') { wide = 0; k += 32; }   /* the other width: narrow here */
        if (k == 'n') { if (!star) { int64_t v = s - from; memcpy(__builtin_ms_va_arg(a, void *), &v, size < 0 ? 4 : (size_t)size); } continue; }
        if (k != 'c' && k != '[') while (s < e && wspace(*s)) s++;
        if (s == e) return done || tried ? done : -1;
        tried = 1;
        if (k == 'c' || k == 's' || k == '[') {
            const u16 *set = 0, *end = 0; int not = 0;
            if (k == '[') { set = f + 1; if (*set == '^') not = 1, set++; end = set; if (*end == ']') end++; while (*end && *end != ']') end++; if (!*end) return done; f = end; }
            void *o = star ? 0 : __builtin_ms_va_arg(a, void *); uint64_t room = ~0ull; if (secure && !star) room = (uint32_t)__builtin_ms_va_arg(a, uint32_t);
            uint64_t max = width ? (uint64_t)width : k == 'c' ? 1 : ~0ull, n = 0;
            while (s + n < e && n < max && (k == 'c' || (k == 's' ? !wspace(s[n]) : in_set(set, end, s[n]) != not))) n++;
            if (!n || (k == 'c' && n < max)) return done;
            if (o) {
                if (n + (k != 'c') > room) { if (room) { if (wide) *(u16 *)o = 0; else *(char *)o = 0; } errno = 12; return done; }
                for (uint64_t i = 0; i < n; i++) if (wide) ((u16 *)o)[i] = s[i]; else ((char *)o)[i] = s[i] < 256 ? (char)s[i] : '?';
                if (k != 'c') { if (wide) ((u16 *)o)[n] = 0; else ((char *)o)[n] = 0; }
                done++;
            }
            s += n; continue;
        }
        char t[400]; int real = k < 128 && strchr("aefgAEFG", k) != 0, base = k == 'd' || k == 'u' ? 10 : k == 'i' ? 0 : k == 'o' ? 8 : k == 'x' || k == 'X' || k == 'p' ? 16 : -1;
        if (!real && base < 0) return done;
        int n = number(s, e, t, sizeof t, width, base, real); if (!n) return done; s += n; if (star) continue;
        void *o = __builtin_ms_va_arg(a, void *);
        if (real) { if (size == 4) { float v = strtof(t, 0); memcpy(o, &v, 4); } else { double v = strtod(t, 0); memcpy(o, &v, 8); } }
        else { uint64_t v = t[0] == '-' || k == 'd' || k == 'i' ? (uint64_t)strtoll(t, 0, base) : strtoull(t, 0, base); memcpy(o, &v, k == 'p' ? 8 : size < 0 ? 4 : (size_t)size); }
        done++;
    }
    return done;
}
C(__stdio_common_vswscanf, int, uint64_t opt, const u16 *s, uint64_t n, const u16 *f, void *l, __builtin_ms_va_list a) { if (!s || !f) { errno = 22; return -1; } return wscan(s, n, f, opt & 1, a); }

/* ---- thread-pool timers. One thread for each, started when the timer is first set. SetThreadpoolTimer with no time
   stops it; a wait returns when no callback runs, and with cancel drops the ones to come. A closed timer's record stays,
   as its thread and a late caller may still look at it. */
typedef struct { void *f, *a; pthread_mutex_t m; pthread_cond_t c; uint64_t next, period; pthread_t th; int started, armed, running, closed; } tptimer;
static uint64_t now_ns(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }
static WINAPI64 uint32_t timer_thread(void *p) {
    tptimer *t = p; pthread_mutex_lock(&t->m); t->th = pthread_self();
    while (!t->closed) {
        if (!t->armed) { pthread_cond_wait(&t->c, &t->m); continue; }
        uint64_t now = now_ns();
        if (now < t->next) { uint64_t d = t->next - now; struct timespec ts = {(time_t)(d / 1000000000), (long)(d % 1000000000)}; pthread_cond_timedwait_relative_np(&t->c, &t->m, &ts); continue; }
        if (t->period) { t->next += t->period; if (t->next < now) t->next = now; } else t->armed = 0;
        t->running = 1; pthread_mutex_unlock(&t->m);
        GCALL(void, t->f, 3, (void *)t, t->a, (void *)t);
        pthread_mutex_lock(&t->m); t->running = 0; pthread_cond_broadcast(&t->c);
    }
    pthread_mutex_unlock(&t->m); return 0;
}
K(CreateThreadpoolTimer, void *, void *f, void *a, void *env) {
    if (!f) { err(87); return 0; } tptimer *t = calloc(1, sizeof *t); if (!t) { err(8); return 0; }
    t->f = f; t->a = a; pthread_mutex_init(&t->m, 0); pthread_cond_init(&t->c, 0); return t; }
static int timer_set(tptimer *t, const int64_t *due, uint32_t ms) {   /* whether it was set before */
    if (!t) return 0;
    pthread_mutex_lock(&t->m); int was = t->armed; t->armed = 0;
    if (due && !t->closed) {
        int64_t in = 0;   /* 100 ns: negative is from now, the rest a date since 1601 */
        if (*due < 0) in = *due == INT64_MIN ? INT64_MAX : -*due;
        else if (*due) { struct timespec n; clock_gettime(CLOCK_REALTIME, &n); in = *due - (((int64_t)n.tv_sec + 11644473600ll) * 10000000ll + n.tv_nsec / 100); if (in < 0) in = 0; }
        if (in > 315360000000000000ll) in = 315360000000000000ll / 10;   /* a thousand years: never */
        t->next = now_ns() + (uint64_t)in * 100; t->period = (uint64_t)ms * 1000000; t->armed = 1;
        if (!t->started) t->started = w64_thread((void *)timer_thread, t, 0, 0) != 0;
    }
    pthread_cond_broadcast(&t->c); pthread_mutex_unlock(&t->m); return was; }
K(SetThreadpoolTimer, void, void *t, const int64_t *due, uint32_t ms, uint32_t window) { timer_set(t, due, ms); }
K(SetThreadpoolTimerEx, int, void *t, const int64_t *due, uint32_t ms, uint32_t window) { return timer_set(t, due, ms); }
K(IsThreadpoolTimerSet, int, tptimer *t) { if (!t) return 0; pthread_mutex_lock(&t->m); int r = t->armed; pthread_mutex_unlock(&t->m); return r; }
K(WaitForThreadpoolTimerCallbacks, void, tptimer *t, int cancel) {
    if (!t) return; pthread_mutex_lock(&t->m); if (cancel) t->armed = 0;
    while (t->running && !pthread_equal(t->th, pthread_self())) pthread_cond_wait(&t->c, &t->m);
    pthread_mutex_unlock(&t->m); }
K(CloseThreadpoolTimer, void, tptimer *t) { if (!t) return; pthread_mutex_lock(&t->m); t->armed = 0; t->closed = 1; pthread_cond_broadcast(&t->c); pthread_mutex_unlock(&t->m); }

/* ---- the environment and text types in 8 bits */
K(GetEnvironmentStrings, char *, void) {
    WINAPI64 u16 *(*get)(void) = w64_native_fn("KERNEL32.dll", "GetEnvironmentStringsW"); WINAPI64 int (*drop)(void *) = w64_native_fn("KERNEL32.dll", "FreeEnvironmentStringsW");
    u16 *w = get ? get() : 0; if (!w) return 0;
    size_t n = 0; while (w[n]) n += wlen(w + n) + 1;
    char *o = calloc(n + 2, 1); for (size_t i = 0; o && i < n; i++) o[i] = w[i] < 256 ? (char)w[i] : '?';
    if (drop) drop(w); return o; }
W64ADDR(KERNEL32, GetEnvironmentStringsA, w_KERNEL32_GetEnvironmentStrings)
K(FreeEnvironmentStringsA, int, char *p) { free(p); return 1; }
K(GetStringTypeA, int, uint32_t locale, uint32_t type, const char *s, int n, u16 *o) {
    if (!s || !o || !n) { err(87); return 0; } if (n < 0) n = (int)strlen(s) + 1;
    WINAPI64 int (*f)(uint32_t, const u16 *, int, u16 *) = w64_native_fn("KERNEL32.dll", "GetStringTypeW"); u16 *w = f ? malloc(2 * (size_t)n) : 0; if (!w) { err(8); return 0; }
    for (int i = 0; i < n; i++) w[i] = (uint8_t)s[i]; int r = f(type, w, n, o); free(w); return r; }

/* ---- regions: the one that GetUserGeoID gives (pro.c), the United States */
static const char *geo(int id, uint32_t type) {
    if (id != 244) return 0;
    switch (type) { case 1: return "244"; case 2: return "39.45"; case 3: return "-98.908"; case 4: return "US"; case 5: return "USA"; case 8: return "United States"; case 9: return "United States of America"; case 12: return "840"; }
    return 0; }
#define GEO(name, T) K(name, int, int id, uint32_t type, T *o, int n, uint16_t lang) { const char *s = geo(id, type); if (!s || n < 0) { err(87); return 0; } \
    int k = (int)strlen(s) + 1; if (!n) return k; if (!o) { err(87); return 0; } if (n < k) { err(122); return 0; } for (int i = 0; i < k; i++) o[i] = (T)s[i]; return k; }
GEO(GetGeoInfoA, char) GEO(GetGeoInfoW, u16)

/* ---- Windows Error Reporting: none here */
K(WerRegisterFile, uint32_t, const u16 *f, int t, uint32_t fl) { return 0x80004001u; }
K(WerUnregisterFile, uint32_t, const u16 *f) { return 0x80004001u; }
W64(advapi32, LookupPrivilegeValueA, int, const char *s, const char *n, uint64_t *id) { err(1313); return 0; }
W64(avrt, AvSetMmThreadCharacteristicsA, void *, const char *n, uint32_t *i) { err(1552); return 0; }
W64(avrt, AvSetMmThreadPriority, int, void *h, int p) { err(6); return 0; }

/* ---- COM: every thread is in the multithreaded apartment here */
W64(ole32, CoGetApartmentType, uint32_t, int *type, int *how) { if (!type || !how) return 0x80070057u; *type = 1; *how = 0; return 0; }
W64(ole32, CoWaitForMultipleHandles, uint32_t, uint32_t f, uint32_t ms, uint32_t n, void **h, uint32_t *which) {
    if (which) *which = 0; if (!h || !which) return 0x80070057u; if (!n) return 0x80010118u;   /* RPC_E_NO_SYNC */
    WINAPI64 uint32_t (*wait)(uint32_t, void **, int, uint32_t) = w64_native_fn("KERNEL32.dll", "WaitForMultipleObjects");
    uint32_t r = wait ? wait(n, h, f & 1, ms) : 0xffffffffu;
    if (r == 0x102) return 0x80010115u; if (r == 0xffffffffu) return 0x80070006u;   /* RPC_S_CALLPENDING, E_HANDLE */
    *which = r; return 0; }

/* The sandbox publishes no Windows shares. These calls return their error directly, not through GetLastError. */
W64(netapi32, NetShareGetInfo, uint32_t, const u16 *server, const u16 *share, uint32_t level, void **out) {
    if (!out) return 87;
    *out = 0;
    if (!share || !*share) return 87;   /* ERROR_INVALID_PARAMETER */
    switch (level) {
        case 0: case 1: case 2: case 501: case 502: case 503: case 1005: return 2310;   /* NERR_NetNameNotFound */
        default: return 124;   /* ERROR_INVALID_LEVEL */
    }
}
W64(netapi32, NetApiBufferAllocate, uint32_t, uint32_t bytes, void **out) {
    if (!out) return 87;
    *out = malloc(bytes ? bytes : 1);
    return *out ? 0 : 8;
}
W64(netapi32, NetApiBufferFree, uint32_t, void *buffer) { free(buffer); return 0; }

/* No Windows power policy or processor frequency data. Success would tell the caller to read an unwritten buffer. */
W64(powrprof, CallNtPowerInformation, uint32_t, uint32_t level, void *in, uint32_t size, void *out, uint32_t room) {
    return 0xc00000bbu;   /* STATUS_NOT_SUPPORTED */
}

/* ---- socket addresses as wide text. A Windows sockaddr_in is 16 bytes and a sockaddr_in6 28, their families 2 and 23 */
W64(ws2_32, WSAStringToAddressW, int, const u16 *s, int family, void *proto, uint8_t *o, int *n) {
    char t[80], *port = 0; int k = 0, six = family == 23, want = six ? 28 : 16; if (!s || !o || !n) { err(10014); return -1; }
    if (family != 2 && !six) { err(10022); return -1; }
    for (; s[k] && k < 79; k++) t[k] = s[k] < 128 ? (char)s[k] : '?'; t[k] = 0; if (s[k]) { err(10022); return -1; }
    char *a = t; if (six && *t == '[') { a = t + 1; char *q = strchr(a, ']'); if (!q || (q[1] && q[1] != ':')) { err(10022); return -1; } if (q[1]) port = q + 2; *q = 0; } else if (!six && (port = strchr(t, ':'))) *port++ = 0;
    uint32_t scope = 0; char *pc = six ? strchr(a, '%') : 0, *e; if (pc) { *pc++ = 0; scope = (uint32_t)strtoul(pc, &e, 10); if (!*pc || *e) { err(10022); return -1; } }
    long p = 0; if (port) { p = strtol(port, &e, 10); if (!isdigit((uint8_t)*port) || *e || p > 65535) { err(10022); return -1; } }
    uint8_t ip[16]; if (inet_pton(six ? AF_INET6 : AF_INET, a, ip) != 1) { err(10022); return -1; }
    if (*n < want) { *n = want; err(10014); return -1; }
    memset(o, 0, (size_t)want); o[0] = (uint8_t)family; o[2] = (uint8_t)(p >> 8); o[3] = (uint8_t)p; memcpy(o + (six ? 8 : 4), ip, six ? 16 : 4); if (six) memcpy(o + 24, &scope, 4);
    *n = want; return 0; }
W64(ws2_32, WSAAddressToStringW, int, const uint8_t *a, uint32_t len, void *proto, u16 *o, uint32_t *n) {
    if (!a || !n) { err(10014); return -1; } int six = a[0] == 23; if (len < (six ? 28u : 16u)) { err(10014); return -1; } if (a[0] != 2 && !six) { err(10022); return -1; }
    char ip[64], t[96], sc[16] = ""; int p = a[2] << 8 | a[3]; uint32_t scope = 0; if (six) memcpy(&scope, a + 24, 4);
    if (!inet_ntop(six ? AF_INET6 : AF_INET, a + (six ? 8 : 4), ip, sizeof ip)) { err(10022); return -1; }
    if (scope) snprintf(sc, sizeof sc, "%%%u", scope);
    if (p) snprintf(t, sizeof t, six ? "[%s%s]:%d" : "%s%s:%d", ip, sc, p); else snprintf(t, sizeof t, "%s%s", ip, sc);
    uint32_t k = (uint32_t)strlen(t) + 1; if (!o || *n < k) { *n = k; err(10014); return -1; }
    for (uint32_t i = 0; i < k; i++) o[i] = (u16)t[i]; *n = k; return 0; }
W64(ws2_32, InetNtopW, const u16 *, int family, const void *a, u16 *o, uint64_t n) {
    char t[64]; if (family != 2 && family != 23) { err(10047); return 0; } if (!a || !o) { err(10014); return 0; }
    if (!inet_ntop(family == 23 ? AF_INET6 : AF_INET, a, t, sizeof t)) { err(10022); return 0; }
    size_t k = strlen(t) + 1; if (n < k) { err(87); return 0; } for (size_t i = 0; i < k; i++) o[i] = (u16)t[i]; return o; }

/* ---- job objects. A program is alone here: it starts no other Windows program, so it is the only one that a job can
   hold, and a job has nothing left to end when it closes. Limits that Windows would enforce (memory, time, how many
   processes) are refused, so that no program counts on them. The handle is an event: it can be waited for and closed */
typedef struct job { void *h; uint32_t flags; int holds; struct job *next; } job;
static pthread_mutex_t g_jobs_lock = PTHREAD_MUTEX_INITIALIZER; static job *g_jobs;
static job *job_of(void *h) { job *j = g_jobs; while (j && (h ? j->h != h : !j->holds)) j = j->next; return j; }   /* no handle: the job that the program is in */
static void *new_job(void) {
    WINAPI64 void *(*make)(void *, int, int, const void *) = w64_native_fn("KERNEL32.dll", "CreateEventW"); void *h = make ? make(0, 1, 0, 0) : 0; if (!h) return 0;
    pthread_mutex_lock(&g_jobs_lock); job *j = job_of(h);   /* a closed job's number can come again */
    if (!j && (j = calloc(1, sizeof *j))) { j->next = g_jobs; g_jobs = j; } if (j) { j->h = h; j->flags = 0; j->holds = 0; }
    pthread_mutex_unlock(&g_jobs_lock); if (!j) err(8); return j ? h : 0; }
K(CreateJobObjectW, void *, void *sa, const u16 *name) { return new_job(); }
K(CreateJobObjectA, void *, void *sa, const char *name) { return new_job(); }
K(AssignProcessToJobObject, int, void *h, void *process) {
    if (process != (void *)-1 || !h) { err(6); return 0; } pthread_mutex_lock(&g_jobs_lock); job *j = job_of(h); if (j) j->holds = 1; pthread_mutex_unlock(&g_jobs_lock); if (!j) err(6); return j != 0; }
K(IsProcessInJob, int, void *process, void *h, int *in) {
    if (!in) { err(87); return 0; } if (process != (void *)-1) { err(6); return 0; }
    pthread_mutex_lock(&g_jobs_lock); job *j = job_of(h); int holds = j && j->holds; pthread_mutex_unlock(&g_jobs_lock); if (h && !j) { err(6); return 0; } *in = holds; return 1; }
/* 2 and 9 are the basic and the extended limits, with their flags after two times */
K(SetInformationJobObject, int, void *h, int what, const void *in, uint32_t n) {
    if (what != 2 && what != 9) { err(50); return 0; } if (!in || n != (what == 2 ? 64u : 144u)) { err(24); return 0; }
    uint32_t f; memcpy(&f, (const uint8_t *)in + 16, 4); if (f & ~0x3c00u) { err(50); return 0; }   /* what happens to the others when it closes or one fails, and who may leave */
    pthread_mutex_lock(&g_jobs_lock); job *j = h ? job_of(h) : 0; if (j) j->flags = f; pthread_mutex_unlock(&g_jobs_lock); if (!j) err(6); return j != 0; }
K(QueryInformationJobObject, int, void *h, int what, void *o, uint32_t n, uint32_t *used) {
    uint32_t want = what == 1 ? 48 : what == 2 ? 64 : what == 3 ? 16 : what == 9 ? 144 : 0; uint8_t b[144] = {0}; if (!want) { err(50); return 0; }
    if (used) *used = want; if (!o || n < want) { err(what == 3 ? 234 : 24); return 0; }
    pthread_mutex_lock(&g_jobs_lock); job *j = job_of(h); job v = j ? *j : (job){0}; pthread_mutex_unlock(&g_jobs_lock); if (!j) { err(h ? 6 : 5); return 0; }
    uint32_t one = (uint32_t)v.holds; uint64_t id = (uint64_t)getpid();
    if (what == 1) { memcpy(b + 36, &one, 4); memcpy(b + 40, &one, 4); }   /* all processes so far, and now */
    else if (what == 3) { memcpy(b, &one, 4); memcpy(b + 4, &one, 4); if (one) memcpy(b + 8, &id, 8); }
    else memcpy(b + 16, &v.flags, 4);
    memcpy(o, b, want); return 1; }

/* ---- how long the program ran. The cycles are at 3 GHz, as the time stamp counter is (runtime/tsc.h) */
K(QueryUnbiasedInterruptTime, int, uint64_t *o) { if (!o) { err(87); return 0; } *o = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 100; return 1; }   /* without the time asleep */
K(QueryProcessCycleTime, int, void *process, uint64_t *o) { if (!o) { err(87); return 0; } if (process != (void *)-1) { err(6); return 0; } *o = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) * 3; return 1; }
K(QueryIdleProcessorCycleTime, int, uint32_t *n, uint64_t *o) {
    natural_t cores = 0; processor_info_array_t t = 0; mach_msg_type_number_t k = 0; if (!n) { err(87); return 0; }
    mach_port_t host = mach_host_self(); kern_return_t r = host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cores, &t, &k); mach_port_deallocate(mach_task_self(), host); if (r) { err(31); return 0; }
    uint32_t want = cores * 8, room = *n; *n = want; int ok = !o || room >= want; if (o && ok) for (natural_t i = 0; i < cores; i++) o[i] = (uint64_t)(uint32_t)t[i * CPU_STATE_MAX + CPU_STATE_IDLE] * 30000000u;   /* ticks of 10 ms */
    vm_deallocate(mach_task_self(), (vm_address_t)t, k * sizeof *t); if (!ok) err(122); return ok; }
FAILS(KERNEL32, GetProcessIoCounters, 50, 0)   /* iOS counts no bytes for a program */

/* ---- files and text */
K(CopyFile2, uint32_t, const u16 *a, const u16 *b, const uint8_t *how) {
    uint32_t size = 0, f = 0; int *cancel = 0; if (!a || !b) return 0x80070057u; if (how) { memcpy(&size, how, 4); if (size < 32) return 0x80070057u; memcpy(&f, how + 4, 4); memcpy(&cancel, how + 8, 8); }
    if (cancel && *cancel) return 0x800704d3u;
    WINAPI64 int (*copy)(const u16 *, const u16 *, int) = w64_native_fn("KERNEL32.dll", "CopyFileW"); if (copy && copy(a, b, f & 1)) return 0;
    uint32_t e = *(uint32_t *)(w64_teb() + 0x68); return 0x80070000u | (e ? e & 0xffff : 31); }
W64(SHLWAPI, PathRenameExtensionW, int, u16 *p, const u16 *ext) {
    if (!p || !ext) return 0; size_t n = wlen(p), at = n; for (size_t i = 0; i < n; i++) if (p[i] == '\\' || p[i] == '/' || p[i] == ' ') at = n; else if (p[i] == '.') at = i;
    size_t k = wlen(ext); if (at + k >= 260) return 0; memcpy(p + at, ext, (k + 1) * 2); return 1; }
C(_strtol_l, int32_t, const char *s, char **e, int base, void *l) { long v = strtol(s, e, base); if (v > INT32_MAX) { errno = 34; v = INT32_MAX; } if (v < INT32_MIN) { errno = 34; v = INT32_MIN; } return (int32_t)v; }

/* ---- what is not here, with the code that Windows has for it */
W64(dsound, DirectSoundCaptureEnumerateW, uint32_t, void *each, void *user) { return each ? 0 : 0x80070057u; }   /* no device to record from: the routine is not called */
W64(dsound, DirectSoundCaptureCreate8, uint32_t, void *id, void **o, void *outer) { if (!o) return 0x80070057u; *o = 0; return 0x88780078u; }   /* DSERR_NODRIVER */
W64(secur32, CompleteAuthToken, uint32_t, void *context, void *token) { return 0x80090302u; }   /* Schannel does not have it either */
FAILS(advapi32, CryptImportKey, 0x80090008u, 0) FAILS(advapi32, CryptEncrypt, 0x80090008u, 0)   /* as the rest of CryptoAPI (gap.c) */
FAILS(crypt32, PFXImportCertStore, 50, 0)
FAILS(dbghelp, SymGetSymFromName64, 487, 0) FAILS(dbghelp, SymFromInlineContext, 487, 0) FAILS(dbghelp, SymGetLineFromInlineContext, 487, 0) FAILS(dbghelp, SymQueryInlineTrace, 487, 0)   /* no symbols */
FAILS(dbghelp, SymAddrIncludeInlineTrace, 0, 0) FAILS(dbghelp, SymSrvStoreFileW, 50, 0)
