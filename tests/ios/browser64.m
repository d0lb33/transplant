/* w64/cef.m as a program uses it: its own objects, laid out as Chromium's, get the page's events on the thread that pumps.
   The argument is the port of the test's server. */
#include "../../w64/loader.c"
#include <assert.h>
#import <Cocoa/Cocoa.h>
#undef NDEBUG
static __thread uint32_t teb[1024]; __thread char *a64_va; void *a64_cb(void *f) { return f; }
uint8_t w64_missing_tab[16]; int w64_plugin_mode, w64_offline; void w64_seh_thread(void) {} void w64_k32_thread_end(void) {}
int w64_wide(const uint16_t *w, char *o, int n) { int i = 0; for (; w[i] && i < n - 1; i++) o[i] = (char)w[i]; o[i] = 0; return i + 1; }
#define F(name, ret, ...) ((ret (*)(__VA_ARGS__))need(name))
static void *need(const char *n) { void *f = find_native("libcef.dll", n); if (!f) { fprintf(stderr, "no %s\n", n); abort(); } return f; }
typedef struct { uint16_t *s; uint64_t n; void *dtor; } text; static text T(const uint16_t *s) { uint64_t n = 0; while (s[n]) n++; return (text){(uint16_t *)s, n, 0}; }
/* an object of the program: size, add, release, one, calls; and its count of users */
typedef struct { uint64_t size; void (*add)(void *); int (*release)(void *), (*one)(void *); void *m[16]; int refs; } thing;
static void t_add(void *s) { __atomic_add_fetch(&((thing *)s)->refs, 1, 5); } static int t_release(void *s) { return !__atomic_sub_fetch(&((thing *)s)->refs, 1, 5); }
#define NEW {160, t_add, t_release, 0, {0}, 0}
static thing app = NEW, process = NEW, client = NEW, life = NEW, page_loads = NEW, shows = NEW, asks = NEW, draws = NEW, task = NEW, visitor = NEW, deleted = NEW;
static void *give(thing *t) { t_add(t); return t; }
#define GIVE(t) static void *give_##t(void *s) { return give(&t); }
GIVE(process) GIVE(life) GIVE(page_loads) GIVE(shows) GIVE(asks) GIVE(draws)
#define CALL(type, o, i, sig, ...) (((type (*) sig)((void **)(o))[4 + (i)])(__VA_ARGS__))
static int let(void *o) { return ((int (*)(void *))((void **)o)[2])(o); }
static pthread_t me; static char said[4000]; static int began, pumped, open_, gone, painted, code, state, task_as, cookies, removed; static void *held;
static void say(const char *f, ...) { assert(pthread_equal(pthread_self(), me)); va_list a; va_start(a, f); vsnprintf(said + strlen(said), sizeof said - strlen(said), f, a); va_end(a); }
static const char *str(const text *t) { static char b[4][600]; static int k; char *o = b[k++ & 3]; int i = 0; for (; t && t->s && i < (int)t->n && i < 599; i++) o[i] = (char)t->s[i]; o[i] = 0; return o; }
static const char *mine(text *t) { const char *s = str(t); if (t) F("cef_string_userfree_utf16_free", void, void *)(t); return s; }
static void on_begin(void *s) { began++; } static void on_pump(void *s, int64_t ms) { assert(ms >= 0 && ms < 100); pumped++; }
static void on_open(void *s, void *b) { open_++; int id = CALL(int, b, 9, (void *), b); assert(id > 0); let(b); } static int on_closing(void *s, void *b) { let(b); return 0; } static void on_gone(void *s, void *b) { gone++; let(b); }
static void on_state(void *s, void *b, int on, int back, int forward) { state = on; say("state %d %d %d\n", on, back, forward); let(b); }
static void on_start(void *s, void *b, void *f, int how) { say("start\n"); let(b); let(f); }
static void on_end(void *s, void *b, void *f, int c) { code = c; say("end %d %s\n", c, mine(CALL(text *, f, 20, (void *), f))); let(b); let(f); }
static void on_error(void *s, void *b, void *f, int c, const text *t, const text *u) { code = c; say("error %d %s\n", c, str(u)); let(b); let(f); }
static void on_address(void *s, void *b, void *f, const text *u) { say("address %s\n", str(u)); let(b); let(f); } static void on_title(void *s, void *b, const text *t) { say("title %s\n", str(t)); let(b); }
static int on_browse(void *s, void *b, void *f, void *r, int again) { char u[600]; strcpy(u, mine(CALL(text *, r, 1, (void *), r))); say("browse %d %s %s\n", again, mine(CALL(text *, r, 3, (void *), r)), u); let(b); let(f); assert(let(r)); return !!strstr(u, "forbidden"); }
static void on_other(void *s, void *b, const text *u, int *run) { say("other %s\n", str(u)); let(b); }
static int rect(void *s, void *b, int *r) { let(b); r[0] = r[1] = 0; r[2] = 64; r[3] = 48; return 1; } static void on_paint(void *s, void *b, int what, uint64_t n, const int *all, const void *p, int w, int h) { assert(!what && n == 1 && w == 64 && h == 48 && ((const uint32_t *)p)[64 * 48 - 1] == ~0u); painted++; let(b); }
static void on_task(void *s) { task_as = F("cef_currently_on", int, int)(6) && !F("cef_currently_on", int, int)(0); }
static int on_cookie(void *s, const text *c, int i, int n, int *del) { cookies++; say("cookie %s=%s\n", str(c), str(c + 1)); return 1; } static void on_deleted(void *s, int n) { removed = n; }
#define WAIT(c) do { for (int i_ = 0; !(c); i_++) { assert(i_ < 1200 || (fprintf(stderr, "waited for %s\n%s", #c, said), 0)); F("cef_do_message_loop_work", void, void)(); usleep(5000); } } while (0)
static void texts(void) {
    struct { char *s; uint64_t n; void *dtor; } b = {0}; text a = {0}, c = {0}; assert(F("cef_string_utf8_to_utf16", int, const char *, uint64_t, text *)("h\xc3\xa9", 3, &a) && a.n == 2 && a.s[1] == 0xe9 && !a.s[2] && F("cef_string_utf16_to_utf8", int, const uint16_t *, uint64_t, void *)(a.s, a.n, &b) && b.n == 3 && !strcmp(b.s, "h\xc3\xa9"));
    assert(F("cef_string_utf16_set", int, const uint16_t *, uint64_t, text *, int)(a.s, a.n, &c, 1) && c.s != a.s && !F("cef_string_utf16_cmp", int, text *, text *)(&a, &c)); c.s[1]++; assert(F("cef_string_utf16_cmp", int, text *, text *)(&a, &c) < 0); F("cef_string_utf16_clear", void, text *)(&a); assert(!a.s && !a.n && !a.dtor); F("cef_string_utf16_clear", void, text *)(&c); F("cef_string_utf8_clear", void, void *)(&b);
    text k = T(u"key"), v = T(u"value"), w = T(u"other"); void *l = F("cef_string_list_alloc", void *, void)(), *m = F("cef_string_map_alloc", void *, void)(), *n = F("cef_string_multimap_alloc", void *, void)(); F("cef_string_list_append", void, void *, text *)(l, &k); assert(F("cef_string_list_size", int, void *)(l) == 1 && F("cef_string_list_value", int, void *, int, text *)(l, 0, &a) && a.n == 3 && !F("cef_string_list_value", int, void *, int, text *)(l, 1, &a));
    for (int i = 0; i < 2; i++) { text *x = i ? &w : &v; F("cef_string_map_append", int, void *, text *, text *)(m, &k, x); F("cef_string_multimap_append", int, void *, text *, text *)(n, &k, x); } assert(F("cef_string_map_size", int, void *)(m) == 1 && F("cef_string_multimap_size", int, void *)(n) == 2 && F("cef_string_map_value", int, void *, int, text *)(m, 0, &a) && a.n == 5 && a.s[0] == 'o' && F("cef_string_multimap_key", int, void *, int, text *)(n, 1, &a) && a.n == 3);
    F("cef_string_utf16_clear", void, text *)(&a); F("cef_string_list_free", void, void *)(l); F("cef_string_map_free", void, void *)(m); F("cef_string_multimap_free", void, void *)(n); }
static void load(void *f, int port, const char *path) { char u[200]; snprintf(u, sizeof u, "http://127.0.0.1:%d%s", port, path); text t = {0}; F("cef_string_utf8_to_utf16", int, const char *, uint64_t, text *)(u, strlen(u), &t); said[0] = 0; code = 0; CALL(void, f, 12, (void *, const text *), f, &t); F("cef_string_utf16_clear", void, text *)(&t); }
static void *program(void *port_) {
    int port = (int)(intptr_t)port_; me = pthread_self(); pthread_setspecific(g_key, teb); texts();
    uint8_t set[600] = {0}; *(uint64_t *)set = 440; app.m[3] = give_process; process.m[0] = on_begin; process.m[4] = on_pump; client.m[2] = give_shows; client.m[10] = give_life; client.m[11] = give_page_loads; client.m[12] = give_draws; client.m[13] = give_asks;
    life.m[1] = on_open; life.m[2] = on_closing; life.m[3] = on_gone; page_loads.m[0] = on_state; page_loads.m[1] = on_start; page_loads.m[2] = on_end; page_loads.m[3] = on_error; shows.m[0] = on_address; shows.m[1] = on_title; asks.m[0] = on_browse; asks.m[10] = on_other; draws.m[1] = rect; draws.m[6] = on_paint; task.m[0] = on_task; visitor.m[0] = on_cookie; deleted.m[0] = on_deleted;
    int (*start)(void *, void *, void *, void *) = need("cef_initialize"); assert(!start(0, set, give(&app), 0) && !app.refs);   /* not before the versions were compared */
    assert(!strcmp(F("cef_api_hash", const char *, int)(0), "3a3b8b0b3201a9838122d434f1a96e2643e307ad") && !*F("cef_api_hash", const char *, int)(1)); set[64] = 1; assert(!start(0, set, give(&app), 0)); set[64] = 0; assert(start(0, set, give(&app), 0) && began == 1 && pumped && !app.refs && process.refs == 1);
    assert(F("cef_currently_on", int, int)(0) && !F("cef_currently_on", int, int)(6) && F("cef_post_task", int, int, void *)(6, give(&task))); WAIT(task_as); assert(!task.refs);
    uint8_t cs[100] = {0}; void *ctx = F("cef_request_context_create_context", void *, void *, void *)(cs, 0); assert(ctx && *(uint64_t *)ctx == 8 * 22 && !CALL(int, ctx, 2, (void *), ctx)); ((void (*)(void *))((void **)ctx)[1])(ctx);
    void *b = F("cef_browser_host_create_browser_sync", void *, void *, void *, void *, void *, void *)(0, give(&client), 0, 0, ctx); assert(b && open_ == 1 && *(uint64_t *)b == 8 * 25); void *f = CALL(void *, b, 13, (void *), b), *h = CALL(void *, b, 0, (void *), b); assert(*(uint64_t *)f == 8 * 28 && *(uint64_t *)h == 8 * 55); WAIT(painted == 1);
    load(f, port, "/first"); WAIT(code && !state && strstr(said, "title ")); char want[2000]; snprintf(want, sizeof want, "browse 0 GET http://127.0.0.1:%d/first\nstate 1 0 0\naddress http://127.0.0.1:%d/first\nstart\n", port, port); assert(strstr(said, want) == said || (fputs(said, stderr), 0)); assert(code == 200 && strstr(said, "title The first\n") && strstr(said, "/first\nstate 0 0 0\n"));
    load(f, port, "/moved"); WAIT(code && !state); assert(strstr(said, "browse 0 ") && strstr(said, "browse 1 GET") && strstr(said, "/landed?code=7\n") && !strstr(strstr(said, "address"), "/moved") && code == 404);   /* a page of the server's for an error is a page */
    load(f, port, "/forbidden"); WAIT(code); assert(code == -3 && !strstr(said, "address")); assert(strstr(mine(CALL(text *, f, 20, (void *), f)), "/landed"));
    load(f, port, "/to-app"); WAIT(code && !state); assert(code == -3); assert(strstr(said, "browse 1 GET made-up-app://done?code=9\nother made-up-app://done?code=9\n"));   /* how a sign-in goes back to its program */
    load(f, port, "/cut"); WAIT(code); assert(code < -3);
    load(f, port, "/first"); WAIT(code && !state); text js = T(u"history.pushState({}, '', '/pushed')"), none = T(u""); CALL(void, f, 14, (void *, void *, void *, int), f, &js, &none, 0); WAIT(strstr(said, "/pushed\n"));
    void *j = CALL(void *, ctx, 5, (void *, void *), ctx, 0); text site = {0}; char u[60]; snprintf(u, sizeof u, "http://127.0.0.1:%d/", port); F("cef_string_utf8_to_utf16", int, const char *, uint64_t, text *)(u, strlen(u), &site); assert(CALL(int, j, 2, (void *, void *, int, void *), j, &site, 1, give(&visitor))); WAIT(!visitor.refs); assert(cookies == 1 && strstr(said, "cookie visited=yes\n"));
    assert(CALL(int, j, 4, (void *, void *, void *, void *), j, &site, &none, give(&deleted))); WAIT(!deleted.refs); assert(removed == 1); struct { text n, v, d, p; int o[28]; } made = {T(u"made"), T(u"here")}; _Static_assert(sizeof made == 208, "cookie"); assert(CALL(int, j, 3, (void *, void *, void *, void *), j, &site, &made, 0) && CALL(int, j, 1, (void *, void *), j, give(&visitor))); WAIT(!visitor.refs); assert(cookies == 2 && strstr(said, "cookie made=here\n")); let(j); F("cef_string_utf16_clear", void, text *)(&site);
    CALL(void, h, 27, (void *), h); WAIT(painted == 2); CALL(void, h, 1, (void *, int), h, 1); WAIT(gone); assert(!CALL(int, f, 0, (void *), f)); usleep(200000); F("cef_do_message_loop_work", void, void)(); assert(client.refs == 1); let(f); let(h); let(ctx); assert(let(b) && !client.refs);
    assert(!life.refs && !page_loads.refs && !shows.refs && !asks.refs && !draws.refs); F("cef_shutdown", void, void)(); assert(!process.refs && !F("cef_browser_host_create_browser_sync", void *, void *, void *, void *, void *, void *)(0, give(&client), 0, 0, 0) && !client.refs); puts("passed"); exit(0); }
int main(int n, char **v) { pthread_key_create(&g_key, 0); alarm(60); [NSApplication sharedApplication]; [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited]; pthread_t t; pthread_create(&t, 0, program, (void *)(intptr_t)atoi(v[1])); [NSApp run]; }
