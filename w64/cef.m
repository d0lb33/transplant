/* A program's Chromium window (libcef.dll, the Chromium Embedded Framework) on the system's own web view. Halo and other
   Unreal games sign in to an account in one. The page is a sheet over the game with the site's name and a Close button:
   what is typed there goes to the page only, never to the program, which hears where the page went, as from Chromium.

   A program compares cef_api_hash with the version it was built for and goes on only when they are equal, so an answer
   means that every table below has that version's layout: 3.3071.1611, commit 4a19305 (later builds of branch 3071
   have another). Not here: calls
   between a page's scripts and the program, requests the program answers itself, developer tools, printing.

   The program's thread that calls cef_initialize is the browser's: its handlers run there, from
   cef_do_message_loop_work. The web view lives on the main thread, and `ui` brings what it has to say across. */
#include "w64.h"
#include <TargetConditionals.h>
#if !defined(DAISY_W32) && (TARGET_OS_IPHONE || defined(W64_BROWSER_TEST))
#include <dlfcn.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <CommonCrypto/CommonDigest.h>
#import <Foundation/Foundation.h>
#import <CoreText/CoreText.h>
#import <WebKit/WebKit.h>
#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
UIViewController *w64_ios_root_vc(void);
#endif
extern int w64_offline;
#define C(n, r, ...) W64(libcef, n, r, __VA_ARGS__)

/* ---- objects. Each begins with its size and three calls that count its users; its other calls follow in the version's
   order. A call that is null here is one the program's side of the library answers for itself. */
typedef struct owner { _Atomic int refs; void (*die)(struct owner *); } owner;
typedef struct { uint64_t size; void *add, *release, *one; } base;
#define FACE(n) struct { owner *o; base b; void *m[n]; }     /* the program holds &b */
#define OWNER(self) (((owner **)(self))[-1])
static void drop(owner *o) { if (atomic_fetch_sub(&o->refs, 1) == 1) o->die(o); }
static WINAPI64 void o_add(void *s) { atomic_fetch_add(&OWNER(s)->refs, 1); }
static WINAPI64 int o_release(void *s) { owner *o = OWNER(s); int last = atomic_load(&o->refs) == 1; drop(o); return last; }
static WINAPI64 int o_one(void *s) { return atomic_load(&OWNER(s)->refs) == 1; }
#define FACE_INIT(f, own) ((f).o = (own), (f).b = (base){sizeof (f).b + sizeof (f).m, (void *)o_add, (void *)o_release, (void *)o_one})
static void *with_ref(void *face) { if (face) o_add(face); return face; }
static WINAPI64 int yes(void *s) { return 1; }
static WINAPI64 int no(void *s) { return 0; }

/* the program's own objects: call i after the four words above */
#define HAS(h, i) ((h) && ((void **)(h))[4 + (i)])
static int trace(const char *what, int i) { static int on = -1; if (on < 0) on = getenv("W64_TRACE_BROWSER") != 0; if (on) fprintf(stderr, "cef: %s %d\n", what, i); return 0; }   /* W64_TRACE_BROWSER=1: every call to the program, by its variable and its place in the structure, and the page's calls from it */
#define ASK(type, h, i, sig, ...) (trace(#h, i), ((WINAPI64 type (*) sig)A64_FN(((void **)(h))[4 + (i)]))(__VA_ARGS__))
static void let_go(void *h) { if (h && ((void **)h)[2]) ((WINAPI64 int (*)(void *))A64_FN(((void **)h)[2]))(h); }

/* ---- text */
typedef struct { uint16_t *s; uint64_t n; void *dtor; } text;
typedef struct { char *s; uint64_t n; void *dtor; } text8;
static WINAPI64 void text_free(void *p) { free(p); }
static NSString *ns(const text *t) { return t && t->s && t->n ? [NSString stringWithCharacters:t->s length:t->n] : @""; }
static void clear(void **s, uint64_t *n, void **dtor) { if (*s && *dtor) { if (*dtor == (void *)text_free) free(*s); else ((WINAPI64 void (*)(void *))A64_FN(*dtor))(*s); } *s = 0; *n = 0; *dtor = 0; }
static void wipe(text *t) { clear((void **)&t->s, &t->n, &t->dtor); }
static int put16(const uint16_t *s, uint64_t n, text *o) { wipe(o); if (!n) return 1; uint16_t *p = malloc((n + 1) * 2); if (!p) return 0; memcpy(p, s, n * 2); p[n] = 0; *o = (text){p, n, (void *)text_free}; return 1; }
static int put(NSString *s, text *o) { uint64_t n = s.length; uint16_t *p = malloc((n + 1) * 2); if (!p) return 0; [s getCharacters:p range:NSMakeRange(0, n)]; int k = put16(p, n, o); free(p); return k; }
static text *userfree(NSString *s) { if (!s.length) return 0; text *t = calloc(1, sizeof *t); if (t) put(s, t); return t; }
C(cef_string_utf8_clear, void, text8 *t) { if (t) clear((void **)&t->s, &t->n, &t->dtor); }
C(cef_string_utf16_clear, void, text *t) { if (t) wipe(t); }
C(cef_string_utf16_cmp, int, const text *a, const text *b) {
    uint64_t x = a->s ? a->n : 0, y = b->s ? b->n : 0; for (uint64_t i = 0; i < x && i < y; i++) if (a->s[i] != b->s[i]) return a->s[i] < b->s[i] ? -1 : 1; return x == y ? 0 : x < y ? -1 : 1; }
C(cef_string_utf16_set, int, const uint16_t *s, uint64_t n, text *o, int copy) { if (!o) return 0; if (copy) return put16(s, s ? n : 0, o); wipe(o); o->s = (uint16_t *)s; o->n = n; return 1; }
C(cef_string_utf8_to_utf16, int, const char *s, uint64_t n, text *o) { if (!o) return 0; NSString *t = s && n ? [[NSString alloc] initWithBytes:s length:n encoding:NSUTF8StringEncoding] : [@"" retain]; if (!t) { wipe(o); return 0; } int k = put(t, o); [t release]; return k; }
C(cef_string_utf16_to_utf8, int, const uint16_t *s, uint64_t n, text8 *o) {
    if (!o) return 0; w_libcef_cef_string_utf8_clear(o); if (!s || !n) return 1; @autoreleasepool { NSData *d = [[NSString stringWithCharacters:s length:n] dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:YES]; char *p = malloc(d.length + 1); if (!p) return 0; memcpy(p, d.bytes, d.length); p[d.length] = 0; *o = (text8){p, d.length, (void *)text_free}; } return 1; }
C(cef_string_userfree_utf16_free, void, text *t) { if (t) { wipe(t); free(t); } }
/* a list of texts; a map is one with a value after each key */
C(cef_string_list_alloc, void *, void) { return [NSMutableArray new]; }
C(cef_string_list_free, void, NSMutableArray *a) { [a release]; }
C(cef_string_list_size, uint64_t, NSMutableArray *a) { return a.count; }
C(cef_string_list_value, int, NSMutableArray *a, int i, text *o) { return i >= 0 && (NSUInteger)i < a.count && put(a[(NSUInteger)i], o); }
C(cef_string_list_append, void, NSMutableArray *a, const text *t) { @autoreleasepool { [a addObject:ns(t)]; } }
#define MAP(name) \
    C(name##_alloc, void *, void) { return [NSMutableArray new]; } \
    C(name##_free, void, NSMutableArray *a) { [a release]; } \
    C(name##_size, uint64_t, NSMutableArray *a) { return a.count / 2; } \
    C(name##_key, int, NSMutableArray *a, int i, text *o) { return i >= 0 && (NSUInteger)i < a.count / 2 && put(a[(NSUInteger)i * 2], o); } \
    C(name##_value, int, NSMutableArray *a, int i, text *o) { return i >= 0 && (NSUInteger)i < a.count / 2 && put(a[(NSUInteger)i * 2 + 1], o); }
MAP(cef_string_map)
MAP(cef_string_multimap)
C(cef_string_multimap_append, int, NSMutableArray *a, const text *k, const text *v) { @autoreleasepool { [a addObject:ns(k)]; [a addObject:ns(v)]; } return 1; }
C(cef_string_map_append, int, NSMutableArray *a, const text *k, const text *v) {   /* one value for each key */
    @autoreleasepool { NSString *key = ns(k); for (NSUInteger i = 0; i < a.count; i += 2) if ([a[i] isEqual:key]) { a[i + 1] = ns(v); return 1; } } return w_libcef_cef_string_multimap_append(a, k, v); }

/* ---- the browser's thread */
static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static NSMutableArray *g_todo; static pthread_t g_ui; static int g_asked, g_on, g_pages; static __thread int t_as; static void *g_process;   /* t_as: the thread a task was sent to, plus one */
static void ui(void (^b)(void)) { b = [b copy]; pthread_mutex_lock(&g_lock); if (g_on) [g_todo addObject:b]; pthread_mutex_unlock(&g_lock); [b release]; }
static void on_main(void (^b)(void)) { if (pthread_main_np()) b(); else dispatch_async(dispatch_get_main_queue(), b); }
static void soon(void) { if (HAS(g_process, 4)) ASK(void, g_process, 4, (void *, int64_t), g_process, 10); }   /* "call me again in 10 ms": the program may otherwise wait for word */
C(cef_do_message_loop_work, void, void) {
    if (!g_on || !pthread_equal(pthread_self(), g_ui)) return;
    pthread_mutex_lock(&g_lock); NSArray *now = [g_todo copy]; [g_todo removeAllObjects]; pthread_mutex_unlock(&g_lock);
    for (void (^b)(void) in now) @autoreleasepool { b(); }
    [now release]; if (g_on) soon(); }
C(cef_currently_on, int, int thread) { return t_as ? thread == t_as - 1 : !thread && g_on && pthread_equal(pthread_self(), g_ui); }
C(cef_post_task, int, int thread, void *task) { if (!g_on || !HAS(task, 0)) { let_go(task); return 0; } ui(^{ int was = t_as; t_as = thread + 1; ASK(void, task, 0, (void *), task); t_as = was; let_go(task); }); return 1; }
C(cef_log, void, const char *file, int line, int level, const char *what) { if (level >= 2 && what) fprintf(stderr, "cef: %s\n", what); }
C(cef_api_hash, const char *, int which) { if (which) return ""; g_asked = 1; return "3a3b8b0b3201a9838122d434f1a96e2643e307ad"; }
C(cef_register_scheme_handler_factory, int, const text *scheme, const text *domain, void *f) { let_go(f); return 1; }
C(cef_clear_scheme_handler_factories, int, void) { return 1; }

/* ---- where a page's cookies and storage are kept: by the folder the program named, or nowhere */
static Class webkit(const char *n) { static dispatch_once_t once; dispatch_once(&once, ^{ if (!dlopen("/System/Library/Frameworks/WebKit.framework/WebKit", RTLD_LAZY)) fprintf(stderr, "cef: %s\n", dlerror()); }); return NSClassFromString(@(n)); }   /* only a game with a browser pays for it */
static WKWebsiteDataStore *store(NSString *path) {   /* main thread */
    Class c = webkit("WKWebsiteDataStore"); if (!path.length) return [c nonPersistentDataStore]; if (@available(iOS 17, macOS 14, *)) { uint8_t h[32]; NSData *d = [path dataUsingEncoding:NSUTF8StringEncoding]; CC_SHA256(d.bytes, (CC_LONG)d.length, h); return [c dataStoreForIdentifier:[[[NSUUID alloc] initWithUUIDBytes:h] autorelease]]; }
    return [c defaultDataStore]; }
typedef struct { owner o; FACE(18) f; FACE(7) jar; NSString *path; WKWebsiteDataStore *store; void *handler; } context;
static context *g_context;
#define CTX(s) ((context *)OWNER(s))
static void context_die(owner *o) { context *c = (context *)o; let_go(c->handler); WKWebsiteDataStore *s = c->store; if (s) on_main(^{ [s release]; }); [c->path release]; free(c); }
static WKWebsiteDataStore *store_of(context *c) { if (!c->store) c->store = [store(c->path) retain]; return c->store; }   /* main thread; the caller holds the context */
static void done(void *callback) { if (callback) ui(^{ if (HAS(callback, 0)) ASK(void, callback, 0, (void *), callback); let_go(callback); }); }
static WINAPI64 int ctx_same(void *s, void *x) { int r = x && OWNER(x) == OWNER(s); if (x) o_release(x); return r; }
static WINAPI64 int ctx_global(void *s) { return CTX(s) == g_context; }
static WINAPI64 void *ctx_path(void *s) { return userfree(CTX(s)->path); }
static WINAPI64 void *ctx_jar(void *s, void *callback) { done(callback); return with_ref(&CTX(s)->jar.b); }
static WINAPI64 int ctx_scheme(void *s, const text *n, const text *d, void *f) { let_go(f); return 1; }
static WINAPI64 void ctx_done(void *s, void *callback) { done(callback); }
/* its cookies, each with Chromium's fields */
typedef struct { int year, month, weekday, day, hour, minute, second, ms; } when;
typedef struct { text name, value, domain, path; int secure, http; when made, used; int has_end; when end; } cookie;
_Static_assert(sizeof(cookie) == 208, "cef_cookie_t");
static NSCalendar *utc(void) { NSCalendar *c = [[[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian] autorelease]; c.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0]; return c; }
static when time_of(NSDate *d) { NSDateComponents *c = [utc() components:NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitWeekday | NSCalendarUnitDay | NSCalendarUnitHour | NSCalendarUnitMinute | NSCalendarUnitSecond fromDate:d]; return (when){(int)c.year, (int)c.month, (int)c.weekday - 1, (int)c.day, (int)c.hour, (int)c.minute, (int)c.second, 0}; }
static NSDate *date_of(const when *w) { NSDateComponents *c = [[NSDateComponents new] autorelease]; c.year = w->year; c.month = w->month; c.day = w->day; c.hour = w->hour; c.minute = w->minute; c.second = w->second; return [utc() dateFromComponents:c]; }
static BOOL belongs(NSHTTPCookie *c, NSURL *u) {
    NSString *h = u.host.lowercaseString, *d = c.domain.lowercaseString, *p = u.path.length ? u.path : @"/"; BOOL site = [d hasPrefix:@"."] ? [h isEqual:[d substringFromIndex:1]] || [h hasSuffix:d] : [h isEqual:d];
    BOOL under = [p isEqual:c.path] || ([p hasPrefix:c.path] && ([c.path hasSuffix:@"/"] || [p characterAtIndex:c.path.length] == '/')); return site && under && (!c.secure || [u.scheme isEqual:@"https"]); }
static void jar(void *s, void (^b)(WKHTTPCookieStore *)) { context *c = CTX(s); atomic_fetch_add(&c->o.refs, 1); on_main(^{ @autoreleasepool { b(store_of(c).httpCookieStore); } drop(&c->o); }); }
static int visit(void *s, NSURL *u, int http, void *visitor) {
    if (!HAS(visitor, 0)) { let_go(visitor); return 0; }
    jar(s, ^(WKHTTPCookieStore *j) { [j getAllCookies:^(NSArray<NSHTTPCookie *> *all) {
        NSMutableArray *mine = [NSMutableArray array]; for (NSHTTPCookie *c in all) if (!u || (belongs(c, u) && (http || !c.HTTPOnly))) [mine addObject:c];
        ui(^{ int n = 0; for (NSHTTPCookie *c in mine) {
                cookie k = {0}; put(c.name, &k.name); put(c.value, &k.value); put(c.domain, &k.domain); put(c.path, &k.path); k.secure = c.secure; k.http = c.HTTPOnly; if (c.expiresDate) { k.has_end = 1; k.end = time_of(c.expiresDate); }
                int gone = 0, more = ASK(int, visitor, 0, (void *, const cookie *, int, int, int *), visitor, &k, n++, (int)mine.count, &gone); wipe(&k.name); wipe(&k.value); wipe(&k.domain); wipe(&k.path);
                if (gone) on_main(^{ [j deleteCookie:c completionHandler:nil]; }); if (!more) break; }
            let_go(visitor); }); }]; }); return 1; }
static WINAPI64 void jar_schemes(void *s, void *list, void *callback) { done(callback); }
static WINAPI64 int jar_all(void *s, void *visitor) { return visit(s, 0, 1, visitor); }
static WINAPI64 int jar_url(void *s, const text *url, int http, void *visitor) { NSURL *u = [NSURL URLWithString:ns(url)]; if (!u.host) { let_go(visitor); return 0; } return visit(s, u, http, visitor); }
static WINAPI64 int jar_set(void *s, const text *url, const cookie *k, void *callback) {
    NSURL *u = [NSURL URLWithString:ns(url)]; if (!u.host || !k) { let_go(callback); return 0; } NSString *domain = ns(&k->domain), *path = ns(&k->path);
    NSMutableDictionary *p = [NSMutableDictionary dictionaryWithDictionary:@{NSHTTPCookieName: ns(&k->name), NSHTTPCookieValue: ns(&k->value), NSHTTPCookieDomain: domain.length ? domain : u.host, NSHTTPCookiePath: path.length ? path : @"/"}];
    if (k->secure) p[NSHTTPCookieSecure] = @"TRUE"; if (k->http) p[@"HttpOnly"] = @"TRUE"; if (k->has_end) p[NSHTTPCookieExpires] = date_of(&k->end); NSHTTPCookie *c = [NSHTTPCookie cookieWithProperties:p]; if (!c) { let_go(callback); return 0; }
    jar(s, ^(WKHTTPCookieStore *j) { [j setCookie:c completionHandler:^{ if (callback) ui(^{ if (HAS(callback, 0)) ASK(void, callback, 0, (void *, int), callback, 1); let_go(callback); }); }]; }); return 1; }
static WINAPI64 int jar_delete(void *s, const text *url, const text *name, void *callback) {
    NSURL *u = [NSURL URLWithString:ns(url)]; NSString *n = ns(name); if (ns(url).length && !u.host) { let_go(callback); return 0; }
    jar(s, ^(WKHTTPCookieStore *j) { [j getAllCookies:^(NSArray<NSHTTPCookie *> *all) {
        dispatch_group_t left = dispatch_group_create(); int k = 0; for (NSHTTPCookie *c in all) if ((!u || (n.length ? belongs(c, u) : [u.host isEqual:c.domain])) && (!n.length || [n isEqual:c.name])) { k++; dispatch_group_enter(left); [j deleteCookie:c completionHandler:^{ dispatch_group_leave(left); }]; }
        dispatch_group_notify(left, dispatch_get_main_queue(), ^{ if (callback) ui(^{ if (HAS(callback, 0)) ASK(void, callback, 0, (void *, int), callback, k); let_go(callback); }); }); dispatch_release(left); }]; }); return 1; }
static WINAPI64 int jar_place(void *s, const text *path, int keep, void *callback) { done(callback); return 1; }   /* it is the context's */
static WINAPI64 int jar_flush(void *s, void *callback) { done(callback); return 1; }
static context *context_new(NSString *path, void *handler) {
    context *c = calloc(1, sizeof *c); if (!c) return 0; c->o.refs = 1; c->o.die = context_die; c->path = [path copy]; c->handler = handler; FACE_INIT(c->f, &c->o); FACE_INIT(c->jar, &c->o); void **m = c->f.m, **j = c->jar.m;
    m[0] = m[1] = (void *)ctx_same; m[2] = (void *)ctx_global; m[4] = (void *)ctx_path; m[5] = (void *)ctx_jar; m[6] = (void *)ctx_scheme; m[7] = (void *)yes; m[14] = m[15] = (void *)ctx_done;
    j[0] = (void *)jar_schemes; j[1] = (void *)jar_all; j[2] = (void *)jar_url; j[3] = (void *)jar_set; j[4] = (void *)jar_delete; j[5] = (void *)jar_place; j[6] = (void *)jar_flush; return c; }
C(cef_request_context_create_context, void *, const uint8_t *settings, void *handler) { @autoreleasepool { context *c = context_new(settings ? ns((const text *)(settings + 8)) : @"", handler); return c ? &c->f.b : 0; } }
C(cef_cookie_manager_get_global_manager, void *, void *callback) { if (!g_context) { let_go(callback); return 0; } done(callback); return with_ref(&g_context->jar.b); }

/* ---- a page: the browser, its host and its one frame */
@class DaisyBrowser;
typedef struct { owner o; FACE(21) browser; FACE(51) host; FACE(24) frame; int id; void *client; context *ctx; DaisyBrowser *view; NSString *url; _Atomic int hidden, loading, back, forward, seen, closed; } page;
#define PAGE(s) ((page *)OWNER(s))
enum { DISPLAY = 2, LIFE = 10, LOAD = 11, RENDER = 12, REQUEST = 13 };   /* cef_client_t */
static void page_die(owner *o) { page *p = (page *)o; let_go(p->client); drop(&p->ctx->o); [p->url release]; free(p); }
/* the client's handler of a kind, for the length of a block, on the browser's thread */
static void tell(page *p, int kind, void (^b)(void *h)) { if (!HAS(p->client, kind)) return; void *h = ASK(void *, p->client, kind, (void *), p->client); if (h) { b(h); let_go(h); } }
#define BROWSER(p) with_ref(&(p)->browser.b)
#define FRAME(p) with_ref(&(p)->frame.b)
static void later(page *p, void (^b)(void)) { atomic_fetch_add(&p->o.refs, 1); ui(^{ if (!p->closed) b(); drop(&p->o); }); }
static NSString *url_of(page *p) { pthread_mutex_lock(&g_lock); NSString *u = [[p->url retain] autorelease]; pthread_mutex_unlock(&g_lock); return u; }
static void went(page *p, NSString *u) {   /* the address the program is told, once for each */
    pthread_mutex_lock(&g_lock); BOOL same = [p->url isEqual:u]; if (!same) { [p->url release]; p->url = [u copy]; } pthread_mutex_unlock(&g_lock); if (same) return;
    later(p, ^{ tell(p, DISPLAY, ^(void *h) { if (!HAS(h, 0)) return; text t = {0}; put(u, &t); ASK(void, h, 0, (void *, void *, void *, const text *), h, BROWSER(p), FRAME(p), &t); wipe(&t); }); }); }
static void loading(page *p, int on) { p->loading = on; int b = p->back, f = p->forward; later(p, ^{ tell(p, LOAD, ^(void *h) { if (HAS(h, 0)) ASK(void, h, 0, (void *, void *, int, int, int), h, BROWSER(p), on, b, f); }); }); }

/* what the page asks for, shown to the program before it goes there */
typedef struct { owner o; FACE(20) f; NSString *url, *method; } request;
static void request_die(owner *o) { request *r = (request *)o; [r->url release]; [r->method release]; free(r); }
static WINAPI64 void *req_url(void *s) { return userfree(((request *)OWNER(s))->url); }
static WINAPI64 void *req_method(void *s) { return userfree(((request *)OWNER(s))->method); }
static WINAPI64 void *req_none(void *s) { return 0; }
static void *request_new(NSURLRequest *n) { request *r = calloc(1, sizeof *r); r->o.refs = 1; r->o.die = request_die; r->url = [n.URL.absoluteString copy]; r->method = [n.HTTPMethod copy]; FACE_INIT(r->f, &r->o); r->f.m[0] = (void *)yes; r->f.m[1] = (void *)req_url; r->f.m[3] = (void *)req_method; r->f.m[6] = r->f.m[8] = (void *)req_none; return &r->f.b; }

static int error_of(NSError *e) {
    if (![e.domain isEqual:NSURLErrorDomain]) return e.code == 102 ? -3 : -2;   /* 102: the program or the page went elsewhere */
    switch (e.code) { case NSURLErrorCancelled: return -3; case NSURLErrorTimedOut: return -7; case NSURLErrorCannotFindHost: case NSURLErrorDNSLookupFailed: return -105; case NSURLErrorCannotConnectToHost: return -102; case NSURLErrorNetworkConnectionLost: return -101;
        case NSURLErrorNotConnectedToInternet: return -106; case NSURLErrorSecureConnectionFailed: return -107; case NSURLErrorServerCertificateHasBadDate: case NSURLErrorServerCertificateNotYetValid: return -201; case NSURLErrorServerCertificateUntrusted: case NSURLErrorServerCertificateHasUnknownRoot: return -202;
        case NSURLErrorBadURL: return -300; case NSURLErrorUnsupportedURL: return -302; case NSURLErrorHTTPTooManyRedirects: return -310; case NSURLErrorBadServerResponse: return -324; } return -2; }
static BOOL ordinary(NSURL *u) { return [@[@"https", @"http", @"about", @"data", @"blob", @"javascript"] containsObject:u.scheme.lowercaseString ?: @""]; }
static void close_page(page *p);

@interface DaisyBrowser : NSObject <WKNavigationDelegate, WKUIDelegate
#if TARGET_OS_IPHONE
, UIAdaptivePresentationControllerDelegate
#endif
> { @public page *p; WKWebView *web; BOOL going; int status;
#if TARGET_OS_IPHONE
    UINavigationController *sheet; UILabel *site; BOOL waiting, away;
#endif
} @end
@implementation DaisyBrowser
- (instancetype)initWithPage:(page *)page {
    if (!(self = [super init])) return nil; p = page; WKWebViewConfiguration *c = [[[(id)webkit("WKWebViewConfiguration") alloc] init] autorelease]; c.websiteDataStore = store_of(p->ctx);
    web = [[(id)webkit("WKWebView") alloc] initWithFrame:CGRectMake(0, 0, 480, 640) configuration:c]; web.navigationDelegate = self; web.UIDelegate = self;
    [web addObserver:self forKeyPath:@"URL" options:0 context:NULL]; [web addObserver:self forKeyPath:@"title" options:0 context:NULL]; return self; }
- (void)end {
    [web removeObserver:self forKeyPath:@"URL"]; [web removeObserver:self forKeyPath:@"title"]; web.navigationDelegate = nil; web.UIDelegate = nil; [web stopLoading];
#if TARGET_OS_IPHONE
    [self show:NO]; [sheet release]; sheet = nil; [site release]; site = nil;
#endif
    [web release]; web = nil; p = 0; }
- (void)observeValueForKeyPath:(NSString *)k ofObject:(id)o change:(NSDictionary *)c context:(void *)x {
    if (!p) return; page *q = p;
    if ([k isEqual:@"URL"]) { if (!going && !web.loading && web.URL) went(p, web.URL.absoluteString); return; }   /* a page may change its address without loading one; one that loads is there when it commits */
    NSString *t = web.title ?: @""; if (t.length) later(q, ^{ tell(q, DISPLAY, ^(void *h) { if (!HAS(h, 1)) return; text s = {0}; put(t, &s); ASK(void, h, 1, (void *, void *, const text *), h, BROWSER(q), &s); wipe(&s); }); }); }
- (void)webView:(WKWebView *)w decidePolicyForNavigationAction:(WKNavigationAction *)a decisionHandler:(void (^)(WKNavigationActionPolicy))go {
    if (!p || !g_on) { go(WKNavigationActionPolicyCancel); return; } if (a.targetFrame && !a.targetFrame.mainFrame) { go(WKNavigationActionPolicyAllow); return; } if (!a.targetFrame) { go(WKNavigationActionPolicyAllow); return; }   /* a new window: below */
    page *q = p; NSURLRequest *n = a.request; int again = going; void (^then)(WKNavigationActionPolicy) = [go copy]; atomic_fetch_add(&q->o.refs, 1);
    ui(^{
        __block int stop = q->closed; if (!stop) tell(q, REQUEST, ^(void *h) { if (HAS(h, 0)) stop = ASK(int, h, 0, (void *, void *, void *, void *, int), h, BROWSER(q), FRAME(q), request_new(n), again); });
        if (!stop && !ordinary(n.URL)) { stop = 1; tell(q, REQUEST, ^(void *h) { int run = 0; if (!HAS(h, 10)) return; text t = {0}; put(n.URL.absoluteString, &t); ASK(void, h, 10, (void *, void *, const text *, int *), h, BROWSER(q), &t, &run); wipe(&t); }); }   /* an address of another program: the program hears of it, and it is not opened */
        dispatch_async(dispatch_get_main_queue(), ^{ if (stop && !again) [self failed:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled userInfo:@{NSURLErrorFailingURLStringErrorKey: n.URL.absoluteString ?: @""}]];   /* Chromium says so; the system says it only of a page that had begun */
            then(stop ? WKNavigationActionPolicyCancel : WKNavigationActionPolicyAllow); [then release]; drop(&q->o); }); }); }
- (void)webView:(WKWebView *)w decidePolicyForNavigationResponse:(WKNavigationResponse *)r decisionHandler:(void (^)(WKNavigationResponsePolicy))go {
    if (r.forMainFrame) status = [r.response isKindOfClass:NSHTTPURLResponse.class] ? (int)((NSHTTPURLResponse *)r.response).statusCode : 200; go(r.canShowMIMEType ? WKNavigationResponsePolicyAllow : WKNavigationResponsePolicyCancel); }
- (void)webView:(WKWebView *)w didStartProvisionalNavigation:(WKNavigation *)n { if (p) { going = YES; status = 0; loading(p, 1); } }
- (void)webView:(WKWebView *)w didCommitNavigation:(WKNavigation *)n {
    if (!p) return; page *q = p; going = NO; p->back = web.canGoBack; p->forward = web.canGoForward; went(p, web.URL.absoluteString ?: @"about:blank"); later(q, ^{ tell(q, LOAD, ^(void *h) { if (HAS(h, 1)) ASK(void, h, 1, (void *, void *, void *, int), h, BROWSER(q), FRAME(q), 0); }); }); p->seen = 1; [self shown]; }
- (void)webView:(WKWebView *)w didFinishNavigation:(WKNavigation *)n { if (!p) return; page *q = p; int code = status; if (web.URL) went(p, web.URL.absoluteString); later(q, ^{ tell(q, LOAD, ^(void *h) { if (HAS(h, 2)) ASK(void, h, 2, (void *, void *, void *, int), h, BROWSER(q), FRAME(q), code); }); }); loading(p, 0); }
- (void)failed:(NSError *)e {
    if (!p) return; page *q = p; going = NO; int code = error_of(e); NSString *u = [e.userInfo[NSURLErrorFailingURLStringErrorKey] description] ?: @"", *t = e.localizedDescription ?: @""; if (code != -3) fprintf(stderr, "cef: a page did not load (%s %ld)\n", e.domain.UTF8String, (long)e.code);
    later(q, ^{ tell(q, LOAD, ^(void *h) { if (!HAS(h, 3)) return; text a = {0}, b = {0}; put(t, &a); put(u, &b); ASK(void, h, 3, (void *, void *, void *, int, const text *, const text *), h, BROWSER(q), FRAME(q), code, &a, &b); wipe(&a); wipe(&b); }); }); loading(p, 0); }
- (void)webView:(WKWebView *)w didFailProvisionalNavigation:(WKNavigation *)n withError:(NSError *)e { [self failed:e]; }
- (void)webView:(WKWebView *)w didFailNavigation:(WKNavigation *)n withError:(NSError *)e { [self failed:e]; }
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)w { if (!p) return; page *q = p; later(q, ^{ tell(q, REQUEST, ^(void *h) { if (HAS(h, 15)) ASK(void, h, 15, (void *, void *, int), h, BROWSER(q), 2); }); }); }
- (void)webViewDidClose:(WKWebView *)w { if (p) close_page(p); }
/* a link to a new window, as a privacy statement: in the browser of the device, so that the sign-in stays where it is */
- (WKWebView *)webView:(WKWebView *)w createWebViewWithConfiguration:(WKWebViewConfiguration *)c forNavigationAction:(WKNavigationAction *)a windowFeatures:(WKWindowFeatures *)f {
#if TARGET_OS_IPHONE
    if ([a.request.URL.scheme.lowercaseString isEqual:@"https"]) [UIApplication.sharedApplication openURL:a.request.URL options:@{} completionHandler:nil];
#endif
    return nil; }
- (void)shown {   /* the sheet follows what the program wants: a page it never shows, as a silent sign-in, stays out of sight */
#if TARGET_OS_IPHONE
    NSString *h = web.URL.host ?: @""; if (site) { site.text = h.length ? [web.URL.scheme isEqual:@"https"] ? h : [@"Not Secure: " stringByAppendingString:h] : @""; [site sizeToFit]; }
    BOOL want = p && !p->hidden && p->seen && !away; if (want == (sheet.presentingViewController != nil)) return; if (!want) { [self show:NO]; return; } if (waiting) return; waiting = YES; [self retain];   /* a moment, for a page that is hidden at once */
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 400 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ waiting = NO; if (p && !p->hidden && !away) [self show:YES]; [self release]; });
#endif
}
#if TARGET_OS_IPHONE
- (void)show:(BOOL)on {
    UIViewController *root = w64_ios_root_vc(); void (^moved)(void) = ^{ [NSNotificationCenter.defaultCenter postNotificationName:@"DaisyCovered" object:nil]; };   /* the pointer is the page's, then the game's again */
    if (!on) { if (sheet.presentingViewController) [sheet.presentingViewController dismissViewControllerAnimated:YES completion:moved]; return; }
    if (!root || root.presentedViewController) { if (sheet.presentingViewController || waiting) return; waiting = YES; [self retain]; dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ waiting = NO; if (p && !p->hidden && !away) [self show:YES]; [self release]; }); return; }
    if (!sheet) {
        UIViewController *c = [[UIViewController new] autorelease]; c.view.backgroundColor = UIColor.systemBackgroundColor; web.translatesAutoresizingMaskIntoConstraints = NO; [c.view addSubview:web]; UILayoutGuide *g = c.view.safeAreaLayoutGuide;
        [NSLayoutConstraint activateConstraints:@[[web.topAnchor constraintEqualToAnchor:g.topAnchor], [web.leadingAnchor constraintEqualToAnchor:g.leadingAnchor], [web.trailingAnchor constraintEqualToAnchor:g.trailingAnchor], [web.bottomAnchor constraintEqualToAnchor:c.view.bottomAnchor]]];
        site = [UILabel new]; site.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline]; site.textColor = UIColor.secondaryLabelColor; site.lineBreakMode = NSLineBreakByTruncatingHead; c.navigationItem.titleView = site;
        c.navigationItem.rightBarButtonItem = [[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose target:self action:@selector(leave)] autorelease];
        sheet = [[UINavigationController alloc] initWithRootViewController:c]; sheet.modalPresentationStyle = UIModalPresentationFormSheet; sheet.preferredContentSize = CGSizeMake(520, 680); sheet.modalInPresentation = YES; }   /* a swipe does not lose what was typed */
    [root presentViewController:sheet animated:YES completion:moved]; [self shown]; }
/* Close puts the page away and leaves the program's own window around it, which knows how to give up: Halo's Escape forgot
   to end the sign-in, its own cross did not. A click where the page was brings it back (h_click). */
- (void)leave { away = YES; [self shown]; }
- (void)back { away = NO; [self shown]; }
#endif
@end

/* ---- the calls on a page */
#define ON_VIEW(p, ...) do { page *q_ = (p); atomic_fetch_add(&q_->o.refs, 1); on_main(^{ @autoreleasepool { DaisyBrowser *v = q_->view; if (v) { __VA_ARGS__; } } drop(&q_->o); }); } while (0)
static void words(void *px, int w, int h) {   /* what the program shows where the page would be */
    CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB(); CGContextRef c = CGBitmapContextCreate(px, (size_t)w, (size_t)h, 8, (size_t)w * 4, rgb, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little); CGColorSpaceRelease(rgb); if (!c) return;
    CTFontRef font = CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, MAX(11, w / 22.0), 0); NSAttributedString *t = [[NSAttributedString alloc] initWithString:@"Click here to show the page" attributes:@{(id)kCTFontAttributeName: (id)font}]; CTLineRef line = CTLineCreateWithAttributedString((CFAttributedStringRef)t);
    double wide = CTLineGetTypographicBounds(line, 0, 0, 0); if (wide < w) { CGContextSetTextPosition(c, (w - wide) / 2, h / 2.0); CTLineDraw(line, c); } CFRelease(line); [t release]; CFRelease(font); CGContextRelease(c); }
static void paint(page *p) {   /* one picture of the size it asked for: the program waits for the first before it counts the page as there */
    later(p, ^{ tell(p, RENDER, ^(void *h) { int r[4] = {0}; if (!HAS(h, 1) || !HAS(h, 6) || !ASK(int, h, 1, (void *, void *, int *), h, BROWSER(p), r) || r[2] < 1 || r[3] < 1 || r[2] > 8192 || r[3] > 8192) return;
        size_t n = (size_t)r[2] * (size_t)r[3] * 4; void *px = malloc(n); if (!px) return; memset(px, 0xff, n); words(px, r[2], r[3]); int all[4] = {0, 0, r[2], r[3]}; ASK(void, h, 6, (void *, void *, int, uint64_t, const int *, const void *, int, int), h, BROWSER(p), 0, 1, all, px, r[2], r[3]); free(px); }); }); }
static void close_page(page *p) {
    atomic_fetch_add(&p->o.refs, 1);
    ui(^{ __block int stay = 0; if (!p->closed) { tell(p, LIFE, ^(void *h) { if (HAS(h, 2)) stay = ASK(int, h, 2, (void *, void *), h, BROWSER(p)); });
            if (!stay && !p->closed) { p->closed = 1; tell(p, LIFE, ^(void *h) { if (HAS(h, 3)) ASK(void, h, 3, (void *, void *), h, BROWSER(p)); }); g_pages--; DaisyBrowser *v = p->view; p->view = 0; on_main(^{ [v end]; [v release]; }); drop(&p->o); } }
        drop(&p->o); }); }
static WINAPI64 void *b_host(void *s) { return with_ref(&PAGE(s)->host.b); }
static WINAPI64 int b_can_back(void *s) { return PAGE(s)->back; }
static WINAPI64 int b_can_forward(void *s) { return PAGE(s)->forward; }
static WINAPI64 void b_back(void *s) { ON_VIEW(PAGE(s), [v->web goBack]); }
static WINAPI64 void b_forward(void *s) { ON_VIEW(PAGE(s), [v->web goForward]); }
static WINAPI64 int b_loading(void *s) { return PAGE(s)->loading; }
static WINAPI64 void b_reload(void *s) { ON_VIEW(PAGE(s), [v->web reload]); }
static WINAPI64 void b_fresh(void *s) { ON_VIEW(PAGE(s), [v->web reloadFromOrigin]); }
static WINAPI64 void b_stop(void *s) { ON_VIEW(PAGE(s), [v->web stopLoading]); }
static WINAPI64 int b_id(void *s) { return PAGE(s)->id; }
static WINAPI64 int b_same(void *s, void *x) { int r = x && OWNER(x) == OWNER(s); if (x) o_release(x); return r; }
static WINAPI64 int b_document(void *s) { return PAGE(s)->seen; }
static WINAPI64 void *b_frame(void *s) { return with_ref(&PAGE(s)->frame.b); }
static WINAPI64 void *b_frame_id(void *s, int64_t id) { return id == PAGE(s)->id ? with_ref(&PAGE(s)->frame.b) : 0; }
static WINAPI64 void *b_frame_name(void *s, const text *n) { return !n || !n->n ? with_ref(&PAGE(s)->frame.b) : 0; }
static WINAPI64 uint64_t b_frames(void *s) { return 1; }
static WINAPI64 void b_frame_ids(void *s, uint64_t *n, int64_t *id) { if (n && *n) { *n = 1; *id = PAGE(s)->id; } }
static WINAPI64 int b_message(void *s, int to, void *m) { let_go(m); return 0; }   /* the page's side has nothing of the program's in it */
static WINAPI64 void *h_browser(void *s) { return with_ref(&PAGE(s)->browser.b); }
static WINAPI64 void h_close(void *s, int force) { trace("close_browser", force); close_page(PAGE(s)); }
static WINAPI64 int h_try_close(void *s) { close_page(PAGE(s)); return 0; }
static WINAPI64 void *h_client(void *s) { void *c = PAGE(s)->client; if (c) ((WINAPI64 void (*)(void *))A64_FN(((void **)c)[1]))(c); return c; }
static WINAPI64 void *h_context(void *s) { return with_ref(&PAGE(s)->ctx->f.b); }
static WINAPI64 double h_zoom(void *s) { return 0; }
static WINAPI64 void h_resized(void *s) { trace("was_resized", 0); paint(PAGE(s)); }
static WINAPI64 void h_paint(void *s, int what) { if (!what) paint(PAGE(s)); }
static WINAPI64 void h_hidden(void *s, int on) { trace("was_hidden", on); page *p = PAGE(s); if (atomic_exchange(&p->hidden, on) == on) return;
#if TARGET_OS_IPHONE
    if (on) ON_VIEW(p, [v back]); else
#endif
    ON_VIEW(p, [v shown]); if (!on) paint(p); }
static WINAPI64 void h_click(void *s, const void *where, int button, int up, int count) {
#if TARGET_OS_IPHONE
    if (!up) ON_VIEW(PAGE(s), [v back]);
#endif
}
static WINAPI64 int h_rate(void *s) { return 30; }
static WINAPI64 void f_request(void *s, void *r) { let_go(r); }
static void load(page *p, NSString *u) { fprintf(stderr, "cef: opens a page of %s\n", [NSURL URLWithString:u].host.UTF8String ?: "no site"); ON_VIEW(p, NSURL *n = [NSURL URLWithString:u]; if (n) [v->web loadRequest:[NSURLRequest requestWithURL:n]]); }   /* the rest of an address may hold a sign-in: not for the log */
static WINAPI64 void f_url(void *s, const text *u) { @autoreleasepool { load(PAGE(s), ns(u)); } }
static WINAPI64 void f_html(void *s, const text *html, const text *u) { @autoreleasepool { NSString *t = ns(html), *b = ns(u); ON_VIEW(PAGE(s), [v->web loadHTMLString:t baseURL:[NSURL URLWithString:b]]); } }
static WINAPI64 void f_script(void *s, const text *code, const text *u, int line) { @autoreleasepool { NSString *t = ns(code); ON_VIEW(PAGE(s), [v->web evaluateJavaScript:t completionHandler:nil]); } }
#define EDIT(name, sel) static WINAPI64 void name(void *s) { ON_VIEW(PAGE(s), [v->web evaluateJavaScript:@"document.execCommand('" sel "')" completionHandler:nil]); }
EDIT(f_undo, "undo") EDIT(f_redo, "redo") EDIT(f_cut, "cut") EDIT(f_copy, "copy") EDIT(f_paste, "paste") EDIT(f_del, "delete") EDIT(f_everything, "selectAll")
static WINAPI64 int f_valid(void *s) { return !PAGE(s)->closed; }
static WINAPI64 void *f_name(void *s) { return 0; }
static WINAPI64 int64_t f_id(void *s) { return PAGE(s)->id; }
static WINAPI64 void *f_where(void *s) { @autoreleasepool { return userfree(url_of(PAGE(s))); } }
C(cef_browser_host_create_browser_sync, void *, const void *window, void *client, const text *url, const void *settings, void *ctx) {
    if (!g_on || w64_offline) { let_go(client); if (ctx) o_release(ctx); return 0; }
    page *p = calloc(1, sizeof *p); if (!p) return 0; static _Atomic int ids; p->o.refs = 2; p->o.die = page_die; p->id = ++ids; p->client = client; p->ctx = ctx ? CTX(ctx) : (atomic_fetch_add(&g_context->o.refs, 1), g_context); g_pages++;   /* one for the program, one while it is open */
    void **b = p->browser.m, **h = p->host.m, **f = p->frame.m; FACE_INIT(p->browser, &p->o); FACE_INIT(p->host, &p->o); FACE_INIT(p->frame, &p->o);
    b[0] = (void *)b_host; b[1] = (void *)b_can_back; b[2] = (void *)b_back; b[3] = (void *)b_can_forward; b[4] = (void *)b_forward; b[5] = (void *)b_loading; b[6] = (void *)b_reload; b[7] = (void *)b_fresh; b[8] = (void *)b_stop; b[9] = (void *)b_id; b[10] = (void *)b_same; b[11] = (void *)no; b[12] = (void *)b_document;
    b[13] = b[14] = (void *)b_frame; b[15] = (void *)b_frame_id; b[16] = (void *)b_frame_name; b[17] = (void *)b_frames; b[18] = (void *)b_frame_ids; b[20] = (void *)b_message;
    h[0] = (void *)h_browser; h[1] = (void *)h_close; h[2] = (void *)h_try_close; h[4] = h[5] = (void *)req_none; h[7] = (void *)h_client; h[8] = (void *)h_context; h[9] = (void *)h_zoom; h[20] = (void *)no; h[23] = (void *)no; h[26] = (void *)yes; h[27] = (void *)h_resized; h[28] = (void *)h_hidden; h[30] = (void *)h_paint; h[32] = (void *)h_click; h[38] = (void *)h_rate;
    f[0] = (void *)f_valid; f[1] = (void *)f_undo; f[2] = (void *)f_redo; f[3] = (void *)f_cut; f[4] = (void *)f_copy; f[5] = (void *)f_paste; f[6] = (void *)f_del; f[7] = (void *)f_everything; f[11] = (void *)f_request; f[12] = (void *)f_url; f[13] = (void *)f_html; f[14] = (void *)f_script; f[15] = f[16] = (void *)yes; f[17] = (void *)f_name; f[18] = (void *)f_id; f[19] = (void *)req_none; f[20] = (void *)f_where; f[21] = (void *)h_browser;
    void (^make)(void) = ^{ @autoreleasepool { p->view = [[DaisyBrowser alloc] initWithPage:p]; } }; if (pthread_main_np()) make(); else dispatch_sync(dispatch_get_main_queue(), make);
    @autoreleasepool { tell(p, LIFE, ^(void *l) { if (HAS(l, 1)) ASK(void, l, 1, (void *, void *), l, BROWSER(p)); }); paint(p); NSString *u = ns(url); if (u.length) load(p, u); } return &p->browser.b; }

/* ---- start and end. cef_settings_t: its size, two switches, two paths, then multi_threaded_message_loop, external_message_pump, windowless, arguments and the cache's path */
C(cef_initialize, int, const void *args, const uint8_t *settings, void *app, void *sandbox) {
    int own; if (g_on || !g_asked || !settings) { let_go(app); return 0; } memcpy(&own, settings + 64, 4); if (own) { fprintf(stderr, "cef: a browser with a thread of its own is not supported\n"); let_go(app); return 0; }
    @autoreleasepool { g_context = context_new(ns((const text *)(settings + 80)), 0); } if (!g_context) return 0; pthread_mutex_lock(&g_lock); g_todo = g_todo ?: [NSMutableArray new]; g_ui = pthread_self(); g_on = 1; pthread_mutex_unlock(&g_lock);
    g_process = HAS(app, 3) ? ASK(void *, app, 3, (void *), app) : 0; let_go(app); fprintf(stderr, "cef: the program's browser is the system's web view\n"); if (HAS(g_process, 0)) ASK(void, g_process, 0, (void *), g_process); soon(); return 1; }
C(cef_shutdown, void, void) {   /* the program closed its pages before, or is ending */
    if (!g_on) return; for (int i = 0; i < 4 && g_todo.count; i++) w_libcef_cef_do_message_loop_work();
    pthread_mutex_lock(&g_lock); g_on = 0; g_todo = nil; pthread_mutex_unlock(&g_lock); let_go(g_process); g_process = 0; drop(&g_context->o); g_context = 0; }   /* what is still waiting is kept, not run: a web view that let go of an unanswered question would stop the program */

/* values and messages for a page's scripts: a program may make them, and they go nowhere */
typedef struct { owner o; FACE(30) f; } blank; static void blank_die(owner *o) { free(o); }
static void *blank_new(void) { blank *b = calloc(1, sizeof *b); b->o.refs = 1; b->o.die = blank_die; FACE_INIT(b->f, &b->o); return &b->f.b; }
static WINAPI64 void *blank_list(void *s) { return blank_new(); }
C(cef_dictionary_value_create, void *, void) { return blank_new(); }
C(cef_list_value_create, void *, void) { return blank_new(); }
C(cef_post_data_create, void *, void) { return blank_new(); }
C(cef_post_data_element_create, void *, void) { return blank_new(); }
C(cef_process_message_create, void *, const text *name) { void *m = blank_new(); ((void **)m)[4 + 4] = (void *)blank_list; return m; }
#endif
