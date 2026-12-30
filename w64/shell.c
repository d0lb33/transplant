/* Shell helpers (SHLWAPI paths and colours), the visual-style calls (no theme is active, so the themed drawing calls report
   failure and programs draw classic controls), printing (no printer), and small KERNEL32/ADVAPI32/SensApi/WININET calls.
   Paths keep Windows rules: '\' or '/' separate, "C:" is a drive, "\\server" is a network path. */
#include "w64.h"
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <malloc/malloc.h>
int w64_hpath(const char *w, char *o, int n); int w64_wide(const uint16_t *, char *, int); void *w64_native_fn(const char *, const char *);
static void err(uint32_t e) { *(uint32_t *)(w64_teb() + 0x68) = e; }
#define H WINAPI64
#define FAILV(D, n, e, v) W64(D, n, uint64_t, void) { err(e); return v; }
static int len(const uint16_t *s) { int n = 0; while (s[n]) n++; return n; }
static int sep(uint16_t c) { return c == '\\' || c == '/'; }
static uint16_t low(uint16_t c) { return c >= 'A' && c <= 'Z' ? c + 32 : c; }

/* ---- SHLWAPI paths */
static int starts_name(uint16_t c, uint16_t next) { return (sep(c) || c == ':') && next && !sep(next); }
W64(SHLWAPI, PathFindFileNameA, const char *, const char *p) { const char *r = p; if (!p) return 0;
    for (const char *q = p; *q; q++) if (starts_name(*q, q[1])) r = q + 1; return r; }
W64(SHLWAPI, PathFindFileNameW, const uint16_t *, const uint16_t *p) { const uint16_t *r = p; if (!p) return 0;
    for (const uint16_t *q = p; *q; q++) if (starts_name(*q, q[1])) r = q + 1; return r; }
W64(SHLWAPI, PathFindExtensionW, const uint16_t *, const uint16_t *p) { const uint16_t *d = 0; if (!p) return 0;
    for (; *p; p++) { if (sep(*p) || *p == ' ') d = 0; else if (*p == '.') d = p; } return d ? d : p; }
W64(SHLWAPI, PathRemoveExtensionW, void, uint16_t *p) { if (!p) return; uint16_t *e = (uint16_t *)w_SHLWAPI_PathFindExtensionW(p); if (e) *e = 0; }
W64(SHLWAPI, PathStripPathW, void, uint16_t *p) { if (!p) return; const uint16_t *f = w_SHLWAPI_PathFindFileNameW(p); if (f != p) memmove(p, f, (len(f) + 1) * 2); }
W64(SHLWAPI, PathGetDriveNumberW, int, const uint16_t *p) { if (!p || !p[0] || p[1] != ':') return -1; uint16_t c = low(p[0]); return c >= 'a' && c <= 'z' ? c - 'a' : -1; }
W64(SHLWAPI, PathIsNetworkPathW, int, const uint16_t *p) { return p && sep(p[0]) && sep(p[1]); }
/* "a\.\b\..\c" -> "a\c"; a ".." never climbs above the root */
W64(SHLWAPI, PathCanonicalizeW, int, uint16_t *o, const uint16_t *p) { if (!o || !p) { err(87); return 0; }
    int n = len(p), k = 0, root = 0; uint16_t t[1040]; if (n > 1023) { err(206); return 0; }
    if (n >= 2 && p[1] == ':') { t[k++] = p[0]; t[k++] = ':'; root = 2; if (sep(p[2])) { t[k++] = '\\'; root = 3; } }
    else if (sep(p[0]) && sep(p[1])) { t[k++] = '\\'; t[k++] = '\\'; root = 2; } else if (sep(p[0])) { t[k++] = '\\'; root = 1; }
    for (int i = root; i <= n;) { int j = i; while (j < n && !sep(p[j])) j++; int m = j - i;
        if (m == 1 && p[i] == '.') ; else if (m == 2 && p[i] == '.' && p[i + 1] == '.') { while (k > root && t[k - 1] == '\\') k--; while (k > root && t[k - 1] != '\\') k--; }
        else if (m) { if (k > root && t[k - 1] != '\\') t[k++] = '\\'; memcpy(t + k, p + i, m * 2); k += m; }
        if (j < n && j == n - 1 && sep(p[j]) && k > root && t[k - 1] != '\\') t[k++] = '\\';   /* keep a trailing separator */
        i = j + 1; }
    if (!k) t[k++] = '\\'; t[k] = 0; if (k + 1 > 260) { err(206); o[0] = 0; return 0; }   /* the caller's buffer is MAX_PATH */
    memcpy(o, t, (k + 1) * 2); return 1; }
W64(SHLWAPI, PathCombineW, uint16_t *, uint16_t *o, const uint16_t *a, const uint16_t *b) { uint16_t t[1100]; int k = 0; if (!o || (!a && !b)) { if (o) o[0] = 0; err(87); return 0; }
    if (b && (sep(b[0]) || (b[0] && b[1] == ':')) ) { if (sep(b[0]) && !sep(b[1]) && a && a[0] && a[1] == ':') { t[0] = a[0]; t[1] = ':'; k = 2; } }
    else if (a) { k = len(a); if (k > 1023) { err(206); o[0] = 0; return 0; } memcpy(t, a, k * 2); if (b && b[0] && k && !sep(t[k - 1])) t[k++] = '\\'; }
    if (b) { int m = len(b); if (k + m > 1023) { err(206); o[0] = 0; return 0; } memcpy(t + k, b, m * 2); k += m; } t[k] = 0;
    if (!w_SHLWAPI_PathCanonicalizeW(o, t)) { o[0] = 0; return 0; } return o; }
W64(SHLWAPI, PathAppendW, int, uint16_t *p, const uint16_t *m) { if (!p || !m) return 0; while (sep(*m)) m++; return w_SHLWAPI_PathCombineW(p, p, m) != 0; }
/* wildcards * and ?, without case, several specs separated by ';' */
static int wild(const uint16_t *s, const uint16_t *e, const uint16_t *p) {
    if (s == e) return !*p;
    if (*s == '*') return wild(s + 1, e, p) || (*p && wild(s, e, p + 1));
    return *p && (*s == '?' || low(*s) == low(*p)) && wild(s + 1, e, p + 1); }
W64(SHLWAPI, PathMatchSpecW, int, const uint16_t *f, const uint16_t *spec) { if (!f || !spec) return 0;
    for (const uint16_t *s = spec; *s;) { while (*s == ' ') s++; const uint16_t *e = s; while (*e && *e != ';') e++; const uint16_t *t = e; while (t > s && t[-1] == ' ') t--;
        if (t - s == 3 && s[0] == '*' && s[1] == '.' && s[2] == '*') return 1; if (t > s && wild(s, t, f)) return 1; s = *e ? e + 1 : e; } return 0; }
/* fit a path into n characters by putting "..." in place of the middle folders */
W64(SHLWAPI, PathCompactPathExW, int, uint16_t *o, const uint16_t *p, uint32_t n, uint32_t fl) { if (!o || !p || !n) return 0; uint32_t l = len(p);
    if (l < n) { memcpy(o, p, (l + 1) * 2); return 1; } const uint16_t *f = w_SHLWAPI_PathFindFileNameW(p); uint32_t fn = len(f);
    if (fn + 4 >= n) { uint32_t k = n > 4 ? n - 4 : 0; memcpy(o, f, k * 2); for (uint32_t i = 0; i < 3 && k + i < n - 1; i++) o[k + i] = '.'; o[n - 1 > k + 3 ? k + 3 : n - 1] = 0; return 1; }
    uint32_t head = n - 1 - fn - 4; memcpy(o, p, head * 2); o[head] = o[head + 1] = o[head + 2] = '.'; o[head + 3] = '\\'; memcpy(o + head + 4, f, (fn + 1) * 2); return 1; }
W64(SHLWAPI, PathCreateFromUrlW, uint32_t, const uint16_t *u, uint16_t *o, uint32_t *n, uint32_t r) {
    static const char fs[] = "file:"; for (int i = 0; i < 5; i++) if (!u || low(u[i]) != fs[i]) return 0x80070057u;
    const uint16_t *s = u + 5; while (*s == '/') s++; uint16_t t[1040]; uint32_t k = 0;
    for (; *s && k < 1030; s++) { if (*s == '%' && s[1] && s[2]) { char h[3] = {(char)s[1], (char)s[2], 0}; t[k++] = (uint16_t)strtol(h, 0, 16); s += 2; } else t[k++] = *s == '/' ? '\\' : *s; }
    t[k] = 0; if (!n || *n <= k) { if (n) *n = k + 1; return 0x80004003u; } memcpy(o, t, (k + 1) * 2); *n = k; return 0; }
W64(SHLWAPI, AssocQueryStringW, uint32_t, uint32_t f, uint32_t s, const uint16_t *a, const uint16_t *x, uint16_t *o, uint32_t *n) { return 0x80070483u; }   /* no file associations */

/* ---- SHLWAPI colours: hue, luminance and saturation run 0..240 as on Windows */
static int hue(int n1, int n2, int h) { if (h < 0) h += 240; if (h > 240) h -= 240;
    if (h < 40) return n1 + ((n2 - n1) * h + 20) / 40; if (h < 120) return n2; if (h < 160) return n1 + ((n2 - n1) * (160 - h) + 20) / 40; return n1; }
W64(SHLWAPI, ColorHLSToRGB, uint32_t, uint16_t h, uint16_t l, uint16_t s) { int r, g, b;
    if (!s) r = g = b = l * 255 / 240; else { int n2 = l <= 120 ? (l * (240 + s) + 120) / 240 : l + s - (l * s + 120) / 240, n1 = 2 * l - n2;
        r = (hue(n1, n2, h + 80) * 255 + 120) / 240; g = (hue(n1, n2, h) * 255 + 120) / 240; b = (hue(n1, n2, h - 80) * 255 + 120) / 240; }
    return (uint32_t)(r & 255) | (uint32_t)(g & 255) << 8 | (uint32_t)(b & 255) << 16; }
W64(SHLWAPI, ColorRGBToHLS, void, uint32_t c, uint16_t *ph, uint16_t *pl, uint16_t *ps) { int r = c & 255, g = c >> 8 & 255, b = c >> 16 & 255;
    int mx = r > g ? (r > b ? r : b) : (g > b ? g : b), mn = r < g ? (r < b ? r : b) : (g < b ? g : b), l = ((mx + mn) * 240 + 255) / 510, h = 160, s = 0;
    if (mx != mn) { int d = mx - mn; s = l <= 120 ? (d * 240 + (mx + mn) / 2) / (mx + mn) : (d * 240 + (510 - mx - mn) / 2) / (510 - mx - mn);
        int rd = ((mx - r) * 40 + d / 2) / d, gd = ((mx - g) * 40 + d / 2) / d, bd = ((mx - b) * 40 + d / 2) / d;
        h = r == mx ? bd - gd : g == mx ? 80 + rd - bd : 160 + gd - rd; if (h < 0) h += 240; if (h > 240) h -= 240; }
    if (ph) *ph = h; if (pl) *pl = l; if (ps) *ps = s; }
W64(SHLWAPI, ColorAdjustLuma, uint32_t, uint32_t c, int n, int scale) { if (!n) return c; uint16_t h, l, s; w_SHLWAPI_ColorRGBToHLS(c, &h, &l, &s);
    int v = scale ? l + l * n / 1000 : l + n * 240 / 1000; v = v < 0 ? 0 : v > 240 ? 240 : v; return w_SHLWAPI_ColorHLSToRGB(h, v, s); }

/* ---- UxTheme: OpenThemeData returns no theme, so these are only reached by programs that skip the check */
W64(uxtheme, CloseThemeData, uint32_t, void *t) { return 0; }
W64(uxtheme, EnableThemeDialogTexture, uint32_t, void *w, uint32_t f) { return 0; }
FAILV(uxtheme, DrawThemeBackground, 0, 0x80004005u) FAILV(uxtheme, DrawThemeParentBackground, 0, 0x80004005u) FAILV(uxtheme, DrawThemeTextEx, 0, 0x80004005u)
FAILV(uxtheme, GetThemePartSize, 0, 0x80004005u) FAILV(uxtheme, GetThemeFont, 0, 0x80004005u) FAILV(uxtheme, GetThemeBackgroundContentRect, 0, 0x80004005u)
FAILV(uxtheme, GetThemeTransitionDuration, 0, 0x80004005u) FAILV(uxtheme, BeginBufferedAnimation, 0, 0)
W64(uxtheme, BufferedPaintRenderAnimation, int, void *w, void *dc) { return 0; }   /* no animation running: the program paints itself */
W64(uxtheme, BufferedPaintStopAllAnimations, uint32_t, void *w) { return 0; }
W64(uxtheme, EndBufferedAnimation, uint32_t, void *a, int upd) { return 0; }
FAILV(dwmapi, DwmGetColorizationColor, 0, 0x80263001u)   /* DWM_E_COMPOSITIONDISABLED: callers fall back to system colours */

/* ---- printing: there is no printer, so a print job never starts */
FAILV(GDI32, StartDocW, 1801, 0) FAILV(GDI32, EndDoc, 1801, -1) FAILV(GDI32, StartPage, 1801, -1) FAILV(GDI32, EndPage, 1801, -1)

/* ---- KERNEL32 */
W64(KERNEL32, CopyFileExW, int, const uint16_t *a, const uint16_t *b, void *prog, void *data, int *cancel, uint32_t f) {
    static H int (*cp)(const uint16_t *, const uint16_t *, int); if (!cp) cp = w64_native_fn("KERNEL32.dll", "CopyFileW"); return cp ? cp(a, b, f & 1) : 0; }
W64(KERNEL32, FreeLibraryWhenCallbackReturns, void, void *inst, void *mod) {}
W64(KERNEL32, GlobalSize, uint64_t, void *p) { return p ? malloc_size(p) : 0; }
W64(KERNEL32, GetStringTypeExW, int, uint32_t lc, uint32_t t, const uint16_t *s, int n, uint16_t *o) {
    static H int (*f)(uint32_t, const uint16_t *, int, uint16_t *); if (!f) f = w64_native_fn("KERNEL32.dll", "GetStringTypeW"); return f ? f(t, s, n, o) : 0; }
W64(KERNEL32, GetStringTypeExA, int, uint32_t lc, uint32_t t, const char *s, int n, uint16_t *o) { if (n < 0) n = (int)strlen(s) + 1; uint16_t *w = malloc((n + 1) * 2);
    for (int i = 0; i < n; i++) w[i] = (uint8_t)s[i]; int r = w_KERNEL32_GetStringTypeExW(lc, t, w, n, o); free(w); return r; }
/* LCMAP_LOWERCASE 0x100, LCMAP_UPPERCASE 0x200; anything else is copied (single-byte text has no other mapping here) */
W64(KERNEL32, LCMapStringA, int, uint32_t lc, uint32_t f, const char *s, int n, char *o, int c) { if (n < 0) n = (int)strlen(s) + 1; if (!c) return n; if (c < n) { err(122); return 0; }
    for (int i = 0; i < n; i++) { char x = s[i]; if (f & 0x100 && x >= 'A' && x <= 'Z') x += 32; else if (f & 0x200 && x >= 'a' && x <= 'z') x -= 32; o[i] = x; } return n; }
FAILV(KERNEL32, QueueUserAPC, 87, 0)   /* no alertable waits run queued calls here: refuse rather than drop it silently */

/* ---- ADVAPI32: UTF-16 if it starts with a byte-order mark, or most high bytes are zero and the low ones are not */
W64(ADVAPI32, IsTextUnicode, int, const uint8_t *b, int n, int *res) { int want = res ? *res : -1, got = 0;
    if (n >= 2 && b[0] == 0xff && b[1] == 0xfe) got |= 8; else if (n >= 2 && b[0] == 0xfe && b[1] == 0xff) got |= 0x80;
    else if (n >= 4) { int z = 0, nz = 0; for (int i = 0; i + 1 < n; i += 2) { z += b[i + 1] == 0; nz += b[i] != 0; } if (z * 10 >= (n / 2) * 9 && nz * 10 >= (n / 2) * 9) got |= 2; }
    if (res) *res = got & want; return (got & want & 0x0a) != 0; }

/* ---- DBGHELP: the PE header of a mapped image or file (Notepad++ checks a plugin's machine type this way before loading it) */
W64(dbghelp, ImageNtHeader, void *, const uint8_t *b) { if (!b || b[0] != 'M' || b[1] != 'Z') { err(193); return 0; } uint32_t o = *(const uint32_t *)(b + 60);
    if (o > 0x10000 || memcmp(b + o, "PE\0\0", 4)) { err(193); return 0; } return (void *)(b + o); }

/* ---- COMCTL32 icons at a chosen size (ordinals 380 and 381): an icon resource loaded at that size */
static uint32_t iconat(void *h, const uint16_t *name, int cx, int cy, void **out) { if (!out) return 0x80004003u; *out = 0;
    static H void *(*li)(void *, const uint16_t *, uint32_t, int, int, uint32_t); if (!li) li = w64_native_fn("USER32.dll", "LoadImageW");
    void *ic = li ? li(h, name, 1, cx, cy, 0) : 0; if (!ic) return 0x80070715u; *out = ic; return 0; }   /* IMAGE_ICON; ERROR_RESOURCE_TYPE_NOT_FOUND */
W64(comctl32, LoadIconWithScaleDown, uint32_t, void *h, const uint16_t *name, int cx, int cy, void **out) { return iconat(h, name, cx, cy, out); }
W64(comctl32, LoadIconMetric, uint32_t, void *h, const uint16_t *name, int lims, void **out) { int s = lims ? 32 : 16; return iconat(h, name, s, s, out); }   /* LIM_SMALL 16, LIM_LARGE 32 */

/* ---- SensApi, WININET, SHELL32 */
W64(SensApi, IsNetworkAlive, int, uint32_t *f) { if (f) *f = 1; return 1; }   /* NETWORK_ALIVE_LAN */
FAILV(SensApi, IsDestinationReachableW, 1231, 0)
FAILV(WININET, InternetCrackUrlW, 12006, 0)   /* ERROR_INTERNET_UNRECOGNIZED_SCHEME: programs then skip their update check */
W64(SHELL32, DragQueryPoint, int, void *h, int32_t *pt) { if (pt) pt[0] = pt[1] = 0; return 1; }
FAILV(SHELL32, SHOpenFolderAndSelectItems, 0, 0x80004005u) FAILV(SHELL32, SHParseDisplayName, 0, 0x80004005u)
/* SHCreateDirectory (SHELL32 ordinal 165): make every missing folder on the path */
W64(SHELL32, SHCreateDirectory, int, void *w, const uint16_t *p) { char a[1024], h[1024]; if (!p || !w64_wide(p, a, 1024) || !w64_hpath(a, h, 1024)) return 3;
    struct stat st; if (!stat(h, &st)) return 183; for (char *q = h + 1; *q; q++) if (*q == '/') { *q = 0; mkdir(h, 0755); *q = '/'; } return mkdir(h, 0755) ? 3 : 0; }
