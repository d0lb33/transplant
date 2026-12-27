/* WinHTTP on NSURLSession: a game's web requests (sign-in, news, cloud saves).

   A WinHTTP session is one NSURLSession with its own cookies and nothing on disk. Requests work both ways Windows has:
   each call waits, or (WINHTTP_FLAG_ASYNC) returns at once and the end is reported to the program's status callback. An
   asynchronous request has a thread of its own, so its callbacks come one after another and in order.

   The request goes out when its whole body is known: at WinHttpSendRequest without a body to follow, otherwise at
   WinHttpReceiveResponse. What arrives waits for the program; past MUCH the transfer stops until it has read some.

   A server's certificate is always checked by the system's rules, whatever the program asks to ignore. Plain http is
   the system's to refuse too (App Transport Security). An app built with --offline reaches nothing. */
#include "w64.h"
#ifndef DAISY_W32
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
extern int w64_offline; void *w64_native_fn(const char *, const char *);
#pragma clang diagnostic ignored "-Wunused-parameter"

enum { SESSION = 1, CONNECTION, REQUEST };
enum { WE_HANDLE = 6, WE_PARAM = 87, WE_SMALL = 122, WE_TIMEOUT = 12002, WE_URL = 12005, WE_SCHEME = 12006, WE_NAME = 12007, WE_OPTION = 12009, WE_CANCELLED = 12017, WE_KIND = 12018, WE_STATE = 12019, WE_CONNECT = 12029,
       WE_LOST = 12030, WE_NOHEADER = 12150, WE_BADANSWER = 12152, WE_REDIRECTS = 12156, WE_TLS = 12175, WE_NOPROXY = 12180 };
enum { SENDING = 0x10, CREATED = 0x400, CLOSING = 0x800, REDIRECT = 0x4000, HEADERS = 0x20000, DATA = 0x40000, READ = 0x80000, WRITTEN = 0x100000, FAILED = 0x200000, SENT = 0x400000 };
enum { DO_RECEIVE = 1, DO_QUERY, DO_READ, DO_WRITE, DO_SEND };   /* as WINHTTP_ASYNC_RESULT names them (API_*) */
enum { MUCH = 8 << 20, OPTIONS = 192 };
typedef struct op { struct op *next; int what; uint8_t *to; uint32_t n; } op;
typedef struct wh {
    struct wh *next, *up; int kind, refs, closed, async; uint64_t cb, ctx; uint32_t mask, opt[OPTIONS];
    NSString *agent; NSURLSession *net; NSMutableDictionary *tasks, *certs;     /* a session */
    NSString *host; int port;                                                   /* a connection */
    NSString *verb, *path, *user, *pass; NSMutableArray *head; int tls;         /* a request */
    NSMutableData *body, *in; size_t at; uint32_t total; int sent, held, told, done; uint32_t fail;
    NSURLSessionDataTask *task; NSHTTPURLResponse *answer; NSArray *back; NSURL *url;
    op *first, *last; int running, busy; pthread_mutex_t m; pthread_cond_t c;
} wh;
static wh *g_all; static pthread_mutex_t g_m = PTHREAD_MUTEX_INITIALIZER;
static void err(uint32_t e) { *(uint32_t *)(w64_teb() + 0x68) = e; }
static int no(uint32_t e) { err(e); return 0; }

/* ---- handles: an address that is no open handle is refused, not followed */
static wh *hold(void *h, int kind) {
    pthread_mutex_lock(&g_m); wh *x = g_all; while (x && x != h) x = x->next;
    if (x && !x->closed && (!kind || x->kind == kind)) x->refs++; else { err(x && !x->closed ? WE_KIND : WE_HANDLE); x = 0; }
    pthread_mutex_unlock(&g_m); return x; }
static void drop(wh *x) {
    while (x) {
        pthread_mutex_lock(&g_m); int left = --x->refs; if (!left) for (wh **p = &g_all; *p; p = &(*p)->next) if (*p == x) { *p = x->next; break; }
        pthread_mutex_unlock(&g_m); if (left) return;
        [x->net finishTasksAndInvalidate]; [x->agent release]; [x->net release]; [x->tasks release]; [x->certs release]; [x->host release]; [x->verb release]; [x->path release]; [x->user release]; [x->pass release]; [x->head release];
        [x->body release]; [x->in release]; [x->task release]; [x->answer release]; [x->back release]; [x->url release];
        wh *up = x->up; pthread_mutex_destroy(&x->m); pthread_cond_destroy(&x->c); free(x); x = up; } }
static wh *made(int kind, wh *up) {   /* takes the caller's hold on up */
    wh *x = calloc(1, sizeof *x); x->kind = kind; x->refs = 1; x->up = up; pthread_mutex_init(&x->m, 0); pthread_cond_init(&x->c, 0);
    if (up) { x->async = up->async; x->cb = up->cb; x->mask = up->mask; x->ctx = up->ctx; memcpy(x->opt, up->opt, sizeof x->opt); }
    pthread_mutex_lock(&g_m); x->next = g_all; g_all = x; pthread_mutex_unlock(&g_m); return x; }
static void tell(wh *x, uint32_t what, void *info, uint32_t n) {
    if (!x->cb || !(x->mask & what)) return; w64_thread_attach();
    ((WINAPI64 void (*)(void *, uint64_t, uint32_t, void *, uint32_t))A64_FN(x->cb))(x, x->ctx, what, info, n); }

/* ---- text */
static NSString *text(const uint16_t *s, int64_t n) { if (!s) return @""; if (n < 0) for (n = 0; s[n]; n++); return [NSString stringWithCharacters:s length:(NSUInteger)n]; }
/* a string answer: sizes in bytes; what is needed counts the closing 0, what was written does not */
static int give(NSString *s, void *o, uint32_t *n) {
    uint32_t need = (uint32_t)s.length * 2; if (!n) return no(WE_PARAM);
    if (!o || *n < need + 2) { *n = need + 2; return no(WE_SMALL); }
    [s getCharacters:o range:NSMakeRange(0, s.length)]; ((uint16_t *)o)[s.length] = 0; *n = need; return 1; }
static int same(NSString *a, NSString *b) { return [a caseInsensitiveCompare:b] == NSOrderedSame; }
static NSUInteger find(NSArray *head, NSString *name) { for (NSUInteger i = 0; i < head.count; i++) if (same(head[i][0], name)) return i; return NSNotFound; }
static NSString *value(NSArray *head, NSString *name) { NSUInteger i = find(head, name); return i == NSNotFound ? nil : head[i][1]; }
static int put(NSMutableArray *head, NSString *lines, uint32_t how) {   /* WINHTTP_ADDREQ_FLAG_* */
    for (NSString *l in [lines componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        NSRange c = [l rangeOfString:@":"]; if (!l.length) continue; if (c.location == NSNotFound || !c.location) return no(WE_PARAM);
        NSString *k = [[l substringToIndex:c.location] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet], *v = [[l substringFromIndex:c.location + 1] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        NSUInteger i = find(head, k); int is = i != NSNotFound;
        if (how & 0x10000000 && is) return no(12155);                             /* ADD_IF_NEW: it is there */
        if (how & 0x80000000) { if (!is && !(how & 0x20000000)) return no(WE_NOHEADER); if (is) [head removeObjectAtIndex:i]; if (v.length) [head addObject:@[k, v]]; continue; }
        if (is) [head replaceObjectAtIndex:i withObject:@[k, [NSString stringWithFormat:@"%@%@%@", head[i][1], how & 0x01000000 ? @"; " : @", ", v]]]; else [head addObject:@[k, v]]; }
    return 1; }
/* a body the program cut into chunks itself ("Transfer-Encoding: chunked"): NSURLSession writes its own framing */
static NSData *unchunked(NSData *d) {
    const char *p = d.bytes; size_t n = d.length, i = 0; NSMutableData *o = [NSMutableData data];
    for (;;) { size_t k = 0; int any = 0; for (; i < n; i++, any = 1) { char c = p[i]; int v = c >= '0' && c <= '9' ? c - '0' : (c | 32) >= 'a' && (c | 32) <= 'f' ? (c | 32) - 'a' + 10 : -1; if (v < 0) break; k = k << 4 | (size_t)v; }
        while (i < n && p[i] != '\n') i++; i++; if (!any || !k) return o; if (i >= n || k > n - i) return nil;
        [o appendBytes:p + i length:k]; i += k + 2; } }

/* ---- the network */
static uint32_t why(NSError *e) {
    if (![e.domain isEqual:NSURLErrorDomain]) return WE_LOST;
    switch (e.code) {
        case NSURLErrorTimedOut: return WE_TIMEOUT;
        case NSURLErrorCancelled: return WE_CANCELLED;
        case NSURLErrorBadURL: case NSURLErrorUnsupportedURL: return WE_URL;
        case NSURLErrorCannotFindHost: case NSURLErrorDNSLookupFailed: case NSURLErrorNotConnectedToInternet: return WE_NAME;
        case NSURLErrorCannotConnectToHost: return WE_CONNECT;
        case NSURLErrorHTTPTooManyRedirects: case NSURLErrorRedirectToNonExistentLocation: return WE_REDIRECTS;
        case NSURLErrorBadServerResponse: case NSURLErrorCannotParseResponse: case NSURLErrorCannotDecodeContentData: case NSURLErrorCannotDecodeRawData: return WE_BADANSWER;
        case NSURLErrorSecureConnectionFailed: case NSURLErrorServerCertificateHasBadDate: case NSURLErrorServerCertificateUntrusted: case NSURLErrorServerCertificateHasUnknownRoot: case NSURLErrorServerCertificateNotYetValid:
        case NSURLErrorClientCertificateRejected: case NSURLErrorClientCertificateRequired: case NSURLErrorAppTransportSecurityRequiresSecureConnection: return WE_TLS;
        default: return WE_LOST; } }
@interface DaisyWinHttp : NSObject <NSURLSessionDataDelegate> { @public wh *s; } @end
static wh *of(wh *s, NSURLSessionTask *t) {   /* held */
    pthread_mutex_lock(&s->m); wh *r = [s->tasks[@(t.taskIdentifier)] pointerValue]; if (r) { pthread_mutex_lock(&g_m); r->refs++; pthread_mutex_unlock(&g_m); } pthread_mutex_unlock(&s->m); return r; }
static void sending(wh *r) { if (r->told) return; r->told = 1; tell(r, SENDING, 0, 0); }
@implementation DaisyWinHttp
- (void)URLSession:(NSURLSession *)n task:(NSURLSessionTask *)t didReceiveChallenge:(NSURLAuthenticationChallenge *)c completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))go {
    wh *r = of(s, t); NSURLProtectionSpace *at = c.protectionSpace;
    if ([at.authenticationMethod isEqual:NSURLAuthenticationMethodServerTrust]) {
        CFArrayRef a = at.serverTrust ? SecTrustCopyCertificateChain(at.serverTrust) : 0;
        if (a && CFArrayGetCount(a)) { NSData *d = (NSData *)SecCertificateCopyData((SecCertificateRef)CFArrayGetValueAtIndex(a, 0)); pthread_mutex_lock(&s->m); s->certs[at.host] = d; pthread_mutex_unlock(&s->m); [d release]; }
        if (a) CFRelease(a);
        if (r) sending(r);   /* where a program looks at the certificate, and may close the request */
        go(NSURLSessionAuthChallengePerformDefaultHandling, nil);
    } else if (r && r->user && !c.previousFailureCount) go(NSURLSessionAuthChallengeUseCredential, [NSURLCredential credentialWithUser:r->user password:r->pass ?: @"" persistence:NSURLCredentialPersistenceNone]);
    else go(NSURLSessionAuthChallengeRejectProtectionSpace, nil);   /* the program gets the 401 and answers it */
    drop(r); }
- (void)URLSession:(NSURLSession *)n task:(NSURLSessionTask *)t willPerformHTTPRedirection:(NSHTTPURLResponse *)a newRequest:(NSURLRequest *)q completionHandler:(void (^)(NSURLRequest *))go {
    wh *r = of(s, t); int stay = !r || r->opt[63] & 2 || r->opt[88] == 1 || (r->opt[88] != 3 && [a.URL.scheme isEqual:@"https"] && ![q.URL.scheme isEqual:@"https"]);   /* opt: policy + 1 */
    if (!stay) { NSString *u = q.URL.absoluteString; uint16_t *w = calloc(u.length + 1, 2); [u getCharacters:w range:NSMakeRange(0, u.length)]; tell(r, REDIRECT, w, (uint32_t)u.length + 1); free(w);
        pthread_mutex_lock(&r->m); [r->url release]; r->url = [q.URL retain]; pthread_mutex_unlock(&r->m); }
    go(stay ? nil : q); drop(r); }
- (void)URLSession:(NSURLSession *)n dataTask:(NSURLSessionDataTask *)t didReceiveResponse:(NSURLResponse *)a completionHandler:(void (^)(NSURLSessionResponseDisposition))go {
    wh *r = of(s, t); if (!r) { go(NSURLSessionResponseCancel); return; } sending(r);
    NSHTTPURLResponse *h = (NSHTTPURLResponse *)a; NSMutableArray *back = [NSMutableArray array]; NSDictionary *f = h.allHeaderFields;
    /* the system has unpacked what came compressed: the program must not do it again, nor trust the packed length */
    NSString *packed = [h valueForHTTPHeaderField:@"Content-Encoding"]; int un = packed.length && !same(packed, @"identity");
    for (NSString *k in f) if (!un || !(same(k, @"Content-Encoding") || same(k, @"Content-Length"))) [back addObject:@[k, f[k]]];
    pthread_mutex_lock(&r->m); [r->answer release]; r->answer = [h retain]; [r->back release]; r->back = [back retain]; pthread_cond_broadcast(&r->c); pthread_mutex_unlock(&r->m);
    go(NSURLSessionResponseAllow); drop(r); }
- (void)URLSession:(NSURLSession *)n dataTask:(NSURLSessionDataTask *)t didReceiveData:(NSData *)d {
    wh *r = of(s, t); if (!r) return; pthread_mutex_lock(&r->m); [r->in appendData:d]; if (!r->held && r->in.length - r->at > MUCH) { r->held = 1; [t suspend]; } pthread_cond_broadcast(&r->c); pthread_mutex_unlock(&r->m); drop(r); }
- (void)URLSession:(NSURLSession *)n task:(NSURLSessionTask *)t didCompleteWithError:(NSError *)e {
    wh *r = of(s, t); if (!r) return; pthread_mutex_lock(&r->m); r->done = 1; r->fail = e ? why(e) : 0; pthread_cond_broadcast(&r->c); pthread_mutex_unlock(&r->m);
    if (getenv("W64_NTRACE")) fprintf(stderr, "winhttp: %s %s%s: %s\n", t.originalRequest.HTTPMethod.UTF8String, t.originalRequest.URL.host.UTF8String, t.originalRequest.URL.path.UTF8String, e ? e.localizedDescription.UTF8String : [NSString stringWithFormat:@"%ld", [t.response isKindOfClass:NSHTTPURLResponse.class] ? (long)((NSHTTPURLResponse *)t.response).statusCode : 0].UTF8String);   /* not the query, the headers or the body: those hold who the user is */
    pthread_mutex_lock(&s->m); [s->tasks removeObjectForKey:@(t.taskIdentifier)]; pthread_mutex_unlock(&s->m); drop(r); drop(r); }   /* the second is the task's own hold */
@end
static uint32_t go(wh *r) {   /* the request with its whole body */
    wh *c = r->up, *s = c->up; if (w64_offline) return WE_NAME;
    int usual = c->port == (r->tls ? 443 : 80); NSString *host = [c->host containsString:@":"] && ![c->host hasPrefix:@"["] ? [NSString stringWithFormat:@"[%@]", c->host] : c->host;
    NSString *u = [NSString stringWithFormat:@"%@://%@%@%@%@", r->tls ? @"https" : @"http", host, usual ? @"" : [NSString stringWithFormat:@":%d", c->port], [r->path hasPrefix:@"/"] ? @"" : @"/", r->path];
    NSURL *url = [NSURL URLWithString:u]; if (!url) return WE_URL;
    NSMutableURLRequest *q = [NSMutableURLRequest requestWithURL:url]; q.HTTPMethod = r->verb; q.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData; q.HTTPShouldHandleCookies = !(r->opt[63] & 1);
    uint32_t wait = r->opt[6], con = r->opt[3]; q.timeoutInterval = !wait || wait == ~0u || !con || con == ~0u ? 86400 : (wait > con ? wait : con) / 1000.0 + 0.5;
    int chunked = 0, coding = 0;
    for (NSArray *h in r->head) {
        if (same(h[0], @"Transfer-Encoding")) { chunked = same(h[1], @"chunked"); continue; }
        if (same(h[0], @"Content-Length") || same(h[0], @"Connection")) continue;   /* the system's own */
        if (same(h[0], @"Accept-Encoding")) coding = 1;
        [q setValue:h[1] forHTTPHeaderField:h[0]]; }
    if (!coding) [q setValue:@"identity" forHTTPHeaderField:@"Accept-Encoding"];     /* Windows asks for no compression unless told to */
    if (s->agent.length && !value(r->head, @"User-Agent")) [q setValue:s->agent forHTTPHeaderField:@"User-Agent"];
    NSData *b = chunked ? unchunked(r->body) : r->body; if (!b) return WE_PARAM;
    if (b.length) { q.HTTPBody = b; if (!value(r->head, @"Content-Type")) [q setValue:@"" forHTTPHeaderField:@"Content-Type"]; }
    pthread_mutex_lock(&s->m);
    if (!s->net) { DaisyWinHttp *d = [DaisyWinHttp new]; d->s = s; NSURLSessionConfiguration *k = NSURLSessionConfiguration.ephemeralSessionConfiguration; k.URLCache = nil; k.HTTPMaximumConnectionsPerHost = 16;
        s->net = [[NSURLSession sessionWithConfiguration:k delegate:d delegateQueue:nil] retain]; [d release]; }
    pthread_mutex_lock(&r->m); [r->url release]; r->url = [url retain]; [r->task release]; r->task = [[s->net dataTaskWithRequest:q] retain]; r->sent = 1; NSURLSessionTask *t = r->task;
    s->tasks[@(t.taskIdentifier)] = [NSValue valueWithPointer:r]; pthread_mutex_lock(&g_m); r->refs++; pthread_mutex_unlock(&g_m);
    int shut = r->closed; pthread_mutex_unlock(&r->m); pthread_mutex_unlock(&s->m); [t resume]; if (shut) [t cancel]; return 0; }

/* ---- what each call does, waiting for its end: on the program's thread, or on the request's own */
static uint32_t answer(wh *r) { pthread_mutex_lock(&r->m); while (!r->answer && !r->done && !r->closed) pthread_cond_wait(&r->c, &r->m); uint32_t e = r->closed ? WE_CANCELLED : r->answer ? 0 : r->fail ? r->fail : WE_LOST; pthread_mutex_unlock(&r->m); return e; }
static uint32_t ready(wh *r, uint32_t *n) {   /* how much can be read now; 0 at the end */
    if (!r->answer) return WE_STATE; pthread_mutex_lock(&r->m); while (r->in.length == r->at && !r->done && !r->closed) pthread_cond_wait(&r->c, &r->m);
    size_t k = r->in.length - r->at; uint32_t e = r->closed ? WE_CANCELLED : k ? 0 : r->fail; *n = k > 0x7fffffff ? 0x7fffffff : (uint32_t)k; pthread_mutex_unlock(&r->m); return e; }
static uint32_t work(wh *r, int what, uint8_t *b, uint32_t n, uint32_t *k) {
    uint32_t e; *k = 0;
    switch (what) {
        case DO_SEND: if (r->total > r->body.length || same(value(r->head, @"Transfer-Encoding") ?: @"", @"chunked")) return w64_offline ? WE_NAME : 0;   /* the rest follows with WinHttpWriteData */
            e = go(r); return e ? e : answer(r);
        case DO_RECEIVE: e = r->sent ? 0 : go(r); return e ? e : answer(r);
        case DO_WRITE: if (r->sent) return WE_STATE; [r->body appendBytes:b length:n]; *k = n; return 0;
        case DO_QUERY: return ready(r, k);
        case DO_READ: if (!n) return 0; if ((e = ready(r, k)) || !*k) return e; pthread_mutex_lock(&r->m); if (*k > n) *k = n; memcpy(b, (const uint8_t *)r->in.bytes + r->at, *k); r->at += *k;
            if (r->at == r->in.length) { [r->in setLength:0]; r->at = 0; } else if (r->at > MUCH / 2) { [r->in replaceBytesInRange:NSMakeRange(0, r->at) withBytes:0 length:0]; r->at = 0; }
            if (r->held && r->in.length - r->at < MUCH / 4) { r->held = 0; [r->task resume]; } pthread_mutex_unlock(&r->m); return 0; }
    return WE_PARAM; }
static void *serve(void *p) {
    wh *r = p; w64_thread_attach(); pthread_setname_np("winhttp request");
    for (;;) @autoreleasepool {
        pthread_mutex_lock(&r->m); while (!r->first && !r->closed) pthread_cond_wait(&r->c, &r->m);
        op *o = r->first; if (o && !(r->first = o->next)) r->last = 0; pthread_mutex_unlock(&r->m); if (!o) break;
        uint32_t k = 0, e = r->closed ? WE_CANCELLED : work(r, o->what, o->to, o->n, &k); if (o->what == DO_WRITE) free(o->to);
        if (e) { struct { uint64_t which; uint32_t why; } a = {(uint64_t)o->what, e}; tell(r, FAILED, &a, sizeof a); }
        else switch (o->what) { case DO_SEND: tell(r, SENT, 0, 0); break; case DO_RECEIVE: tell(r, HEADERS, 0, 0); break; case DO_QUERY: tell(r, DATA, &k, 4); break; case DO_READ: tell(r, READ, o->to, k); break; case DO_WRITE: tell(r, WRITTEN, &k, 4); }
        free(o); }
    void *h = r; tell(r, CLOSING, &h, 8); drop(r); return 0; }
static int act(void *h, int what, const void *b, uint32_t n, uint32_t *k) {
    wh *r = hold(h, REQUEST); if (!r) return 0; uint32_t e = 0, got = 0;
    if (!r->async) { @autoreleasepool { e = work(r, what, (uint8_t *)b, n, &got); } if (k) *k = got; drop(r); return e ? no(e) : 1; }
    op *o = calloc(1, sizeof *o); o->what = what; o->to = (uint8_t *)b; o->n = n; if (what == DO_WRITE) { o->to = malloc(n ? n : 1); memcpy(o->to, b, n); }   /* its buffer is the program's again */
    pthread_mutex_lock(&r->m); if (r->last) r->last->next = o; else r->first = o; r->last = o;
    if (!r->running) { r->running = 1; pthread_mutex_lock(&g_m); r->refs++; pthread_mutex_unlock(&g_m); pthread_t t; pthread_attr_t a; pthread_attr_init(&a); pthread_attr_setstacksize(&a, 1 << 20); pthread_attr_setdetachstate(&a, PTHREAD_CREATE_DETACHED);
        if (pthread_create(&t, &a, serve, r)) { r->running = 0; pthread_mutex_lock(&g_m); r->refs--; pthread_mutex_unlock(&g_m); r->first = r->last = 0; e = 8; } pthread_attr_destroy(&a); }
    pthread_cond_broadcast(&r->c); pthread_mutex_unlock(&r->m); if (e) { if (what == DO_WRITE) free(o->to); free(o); } drop(r); return e ? no(e) : 1; }

/* ---- the functions */
#define H(n, r, ...) W64(winhttp, n, r, __VA_ARGS__)
H(WinHttpOpen, void *, const uint16_t *agent, uint32_t access, const uint16_t *proxy, const uint16_t *bypass, uint32_t fl) { @autoreleasepool {
    wh *s = made(SESSION, 0); s->async = (fl & 0x10000000) != 0; s->agent = [text(agent, -1) copy]; s->tasks = [NSMutableDictionary new]; s->certs = [NSMutableDictionary new]; s->opt[3] = 60000; s->opt[5] = s->opt[6] = 30000; return s; } }
H(WinHttpConnect, void *, void *h, const uint16_t *host, uint16_t port, uint32_t z) { @autoreleasepool {
    wh *s = hold(h, SESSION); if (!s) return 0; if (!host || !*host) { drop(s); err(WE_PARAM); return 0; }
    wh *c = made(CONNECTION, s); c->host = [text(host, -1) copy]; c->port = port; void *me = c; tell(s, CREATED, &me, 8); return c; } }
H(WinHttpOpenRequest, void *, void *h, const uint16_t *verb, const uint16_t *path, const uint16_t *version, const uint16_t *from, const uint16_t **types, uint32_t fl) { @autoreleasepool {
    wh *c = hold(h, CONNECTION); if (!c) return 0; wh *r = made(REQUEST, c); r->tls = (fl & 0x800000) != 0; if (!c->port) c->port = r->tls ? 443 : 80;
    r->verb = [(verb && *verb ? text(verb, -1) : @"GET") copy]; r->head = [NSMutableArray new]; r->body = [NSMutableData new]; r->in = [NSMutableData new];
    NSString *p = text(path, -1); NSRange cut = [p rangeOfString:@"#"]; if (cut.location != NSNotFound) p = [p substringToIndex:cut.location];
    if (![NSURL URLWithString:[@"http://a/" stringByAppendingString:p]]) p = [p stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLQueryAllowedCharacterSet]; r->path = [p copy];
    if (from && *from) [r->head addObject:@[@"Referer", text(from, -1)]];
    if (types) { NSMutableArray *a = [NSMutableArray array]; for (; *types; types++) [a addObject:text(*types, -1)]; if (a.count) [r->head addObject:@[@"Accept", [a componentsJoinedByString:@", "]]]; }
    void *me = r; tell(c, CREATED, &me, 8); return r; } }
H(WinHttpAddRequestHeaders, int, void *h, const uint16_t *s, uint32_t n, uint32_t how) { @autoreleasepool { wh *r = hold(h, REQUEST); if (!r) return 0; int ok = s ? put(r->head, text(s, n == ~0u ? -1 : (int64_t)n), how) : no(WE_PARAM); drop(r); return ok; } }
H(WinHttpSendRequest, int, void *h, const uint16_t *s, uint32_t n, const void *b, uint32_t bn, uint32_t total, uint64_t ctx) { @autoreleasepool {
    wh *r = hold(h, REQUEST); if (!r) return 0; int ok = !s || put(r->head, text(s, n == ~0u ? -1 : (int64_t)n), 0xa0000000u);
    if (ok) {   /* a request can be sent again (after a 401): what is left of the last answer is dropped */
        pthread_mutex_lock(&r->m); if (r->task && !r->done) [r->task cancel]; while (r->task && !r->done) pthread_cond_wait(&r->c, &r->m); pthread_mutex_unlock(&r->m);
        [r->answer release]; r->answer = nil; [r->back release]; r->back = nil; [r->in setLength:0]; r->at = 0; r->sent = r->done = r->told = r->held = 0; r->fail = 0;
        [r->body setLength:0]; if (b && bn) [r->body appendBytes:b length:bn]; r->total = total > bn ? total : bn; if (ctx) r->ctx = ctx; }
    drop(r); return ok && act(h, DO_SEND, 0, 0, 0); } }
H(WinHttpWriteData, int, void *h, const void *b, uint32_t n, uint32_t *k) { if (k) *k = 0; return act(h, DO_WRITE, b, n, k); }
H(WinHttpReceiveResponse, int, void *h, void *z) { return act(h, DO_RECEIVE, 0, 0, 0); }
H(WinHttpQueryDataAvailable, int, void *h, uint32_t *k) { if (k) *k = 0; return act(h, DO_QUERY, 0, 0, k); }
H(WinHttpReadData, int, void *h, void *b, uint32_t n, uint32_t *k) { if (k) *k = 0; return act(h, DO_READ, b, n, k); }
H(WinHttpCloseHandle, int, void *h) { @autoreleasepool {
    wh *x = hold(h, 0); if (!x) return 0; pthread_mutex_lock(&x->m); int first = !x->closed; x->closed = 1; int own = x->running; NSURLSessionTask *t = [[x->task retain] autorelease]; pthread_cond_broadcast(&x->c); pthread_mutex_unlock(&x->m);
    if (first) { if (t) [t cancel]; if (!own) tell(x, CLOSING, &h, 8); drop(x); }   /* the request's own thread says it last */
    drop(x); return 1; } }
H(WinHttpSetStatusCallback, uint64_t, void *h, uint64_t f, uint32_t mask, uint64_t z) { wh *x = hold(h, 0); if (!x) return ~0ull; uint64_t old = x->cb; x->cb = f; x->mask = mask; drop(x); return old; }
H(WinHttpSetTimeouts, int, void *h, int a, int b, int c, int d) { if (a < -1 || b < -1 || c < -1 || d < -1) return no(WE_PARAM); wh *x = hold(h, 0); if (!x) return 0; x->opt[2] = (uint32_t)a; x->opt[3] = (uint32_t)b; x->opt[5] = (uint32_t)c; x->opt[6] = (uint32_t)d; drop(x); return 1; }
H(WinHttpSetCredentials, int, void *h, uint32_t target, uint32_t scheme, const uint16_t *user, const uint16_t *pass, void *z) { @autoreleasepool {
    wh *r = hold(h, REQUEST); if (!r) return 0; [r->user release]; [r->pass release]; r->user = user ? [text(user, -1) copy] : nil; r->pass = pass ? [text(pass, -1) copy] : nil; drop(r); return 1; } }
H(WinHttpQueryAuthSchemes, int, void *h, uint32_t *all, uint32_t *first, uint32_t *target) { @autoreleasepool {
    wh *r = hold(h, REQUEST); if (!r) return 0; int proxy = r->answer.statusCode == 407; NSString *v = r->back ? value(r->back, proxy ? @"Proxy-Authenticate" : @"WWW-Authenticate").lowercaseString : nil; drop(r); if (!v) return no(WE_STATE);
    static const struct { const char *n; uint32_t f; } t[] = {{"basic", 1}, {"ntlm", 2}, {"digest", 8}, {"negotiate", 16}}; uint32_t a = 0, f = 0; NSUInteger at = NSNotFound;
    for (int i = 0; i < 4; i++) { NSRange g = [v rangeOfString:@(t[i].n)]; if (g.location == NSNotFound) continue; a |= t[i].f; if (g.location < at) { at = g.location; f = t[i].f; } }
    if (!a) return no(WE_STATE); if (all) *all = a; if (first) *first = f; if (target) *target = (uint32_t)proxy; return 1; } }
H(WinHttpGetProxyForUrl, int, void *h, const uint16_t *u, void *o, uint8_t *p) { return no(WE_NOPROXY); }   /* the system applies its own proxy settings to each request */
H(WinHttpCheckPlatform, int, void) { return 1; }

static NSString *reason(NSInteger c) {   /* HTTP/2 has none, and NSHTTPURLResponse keeps none */
    switch (c) { case 200: return @"OK"; case 201: return @"Created"; case 202: return @"Accepted"; case 204: return @"No Content"; case 206: return @"Partial Content"; case 301: return @"Moved Permanently"; case 302: return @"Found";
        case 303: return @"See Other"; case 304: return @"Not Modified"; case 400: return @"Bad Request"; case 401: return @"Unauthorized"; case 403: return @"Forbidden"; case 404: return @"Not Found"; case 500: return @"Internal Server Error"; }
    return [NSHTTPURLResponse localizedStringForStatusCode:c].capitalizedString; }
H(WinHttpQueryHeaders, int, void *h, uint32_t what, const uint16_t *name, void *o, uint32_t *n, uint32_t *ix) { @autoreleasepool {
    static NSString *const names[] = {@"MIME-Version", @"Content-Type", @"Content-Transfer-Encoding", @"Content-ID", @"Content-Description", @"Content-Length", @"Content-Language", @"Allow", @"Public", @"Date", @"Expires", @"Last-Modified", @"Message-ID", @"URI",
        @"Derived-From", @"Cost", @"Link", @"Pragma", 0, 0, 0, 0, 0, @"Connection", @"Accept", @"Accept-Charset", @"Accept-Encoding", @"Accept-Language", @"Authorization", @"Content-Encoding", @"Forwarded", @"From", @"If-Modified-Since", @"Location",
        @"Orig-URI", @"Referer", @"Retry-After", @"Server", @"Title", @"User-Agent", @"WWW-Authenticate", @"Proxy-Authenticate", @"Accept-Ranges", @"Set-Cookie", @"Cookie", 0, @"Refresh", @"Content-Disposition", @"Age", @"Cache-Control", @"Content-Base",
        @"Content-Location", @"Content-MD5", @"Content-Range", @"ETag", @"Host", @"If-Match", @"If-None-Match", @"If-Range", @"If-Unmodified-Since", @"Max-Forwards", @"Proxy-Authorization", @"Range", @"Transfer-Encoding", @"Upgrade", @"Vary", @"Via",
        @"Warning", @"Expect", @"Proxy-Connection"};
    wh *r = hold(h, REQUEST); if (!r) return 0; uint32_t k = what & 0xffff; int own = what >> 31; NSArray *head = own ? r->head : r->back; NSHTTPURLResponse *a = r->answer; if (!own && !a) { drop(r); return no(WE_STATE); }
    NSString *v = nil, *line = own ? [NSString stringWithFormat:@"%@ %@ HTTP/1.1", r->verb, r->path] : [NSString stringWithFormat:@"HTTP/1.1 %ld %@", (long)a.statusCode, reason(a.statusCode)];
    if (k == 0xffff) v = name ? value(head, text(name, -1)) : nil; else if (k == 18) v = @"HTTP/1.1"; else if (k == 19) v = own ? nil : [NSString stringWithFormat:@"%ld", (long)a.statusCode]; else if (k == 20) v = own ? nil : reason(a.statusCode); else if (k == 45) v = r->verb;
    else if (k == 21 || k == 22) { NSString *end = k == 21 ? [NSString stringWithCharacters:(const unichar[]){0} length:1] : @"\r\n"; NSMutableString *s = [NSMutableString stringWithFormat:@"%@%@", line, end]; for (NSArray *e in head) [s appendFormat:@"%@: %@%@", e[0], e[1], end]; if (k == 22) [s appendString:end]; v = s; }
    else if (k < sizeof names / sizeof *names && names[k]) v = value(head, names[k]);
    [[v retain] autorelease]; drop(r); if (!v || (ix && *ix)) return no(WE_NOHEADER);   /* the system joins headers of one name: there is only a first */
    int size = what & 0x20000000 ? 4 : what & 0x08000000 ? 8 : what & 0x40000000 ? 16 : 0; if (size && (!n || !o || *n < (uint32_t)size)) { if (n) *n = (uint32_t)size; return no(WE_SMALL); }
    if (size == 4 || size == 8) { uint64_t x = strtoull(v.UTF8String, 0, 10); memcpy(o, &x, (size_t)size); *n = (uint32_t)size; }
    else if (size) { static NSDateFormatter *f; static dispatch_once_t once; dispatch_once(&once, ^{ f = [NSDateFormatter new]; f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"]; f.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0]; f.dateFormat = @"EEE, dd MMM yyyy HH:mm:ss 'GMT'"; });
        NSDate *d = [f dateFromString:v]; if (!d) return no(WE_NOHEADER); time_t t = (time_t)d.timeIntervalSince1970; struct tm m; gmtime_r(&t, &m);
        uint16_t s[8] = {(uint16_t)(m.tm_year + 1900), (uint16_t)(m.tm_mon + 1), (uint16_t)m.tm_wday, (uint16_t)m.tm_mday, (uint16_t)m.tm_hour, (uint16_t)m.tm_min, (uint16_t)m.tm_sec, 0}; memcpy(o, s, 16); *n = 16; }
    else if (!give(v, o, n)) return 0;
    if (ix) ++*ix; return 1; } }
H(WinHttpSetOption, int, void *h, uint32_t k, const void *v, uint32_t n) { @autoreleasepool {
    wh *x = hold(h, 0); if (!x) return 0; int ok = 1;
    if (k == 45 && n >= 8) x->ctx = *(const uint64_t *)v; else if (k == 41 && x->kind == SESSION) { [x->agent release]; x->agent = [text(v, -1) copy]; }
    else if (k == 114 || k >= OPTIONS) ok = no(WE_OPTION);       /* no WebSocket upgrade: a program that can takes its other way */
    else if (k == 88 && n >= 4) x->opt[88] = *(const uint32_t *)v + 1;   /* 0 (never) is a choice too */
    else if (v && n >= 4) x->opt[k] = *(const uint32_t *)v; drop(x); return ok; } }
H(WinHttpQueryOption, int, void *h, uint32_t k, void *o, uint32_t *n) { @autoreleasepool {
    wh *x = hold(h, 0); if (!x) return 0; uint64_t v = 0; uint32_t size = 4; int ok = 1; NSString *s = nil;
    if (k == 45) { v = x->ctx; size = 8; } else if (k == 21) { v = (uint64_t)x->up; size = 8; if (!v) ok = no(WE_KIND); } else if (k == 9) v = (uint64_t)x->kind; else if (k == 31) v = x->kind == REQUEST && x->tls ? 1 : 0;
    else if (k == 34) { pthread_mutex_lock(&x->m); s = [[x->url.absoluteString copy] autorelease]; pthread_mutex_unlock(&x->m); if (!s) ok = no(WE_STATE); } else if (k == 41) { s = [[x->agent copy] autorelease]; if (!s) ok = no(WE_KIND); }
    else if (k == 78) {   /* the server's certificate, as a CERT_CONTEXT the program frees */
        NSData *d = nil; size = 8; if (x->kind == REQUEST) { wh *z = x->up->up; NSString *host = x->url.host ?: x->up->host; pthread_mutex_lock(&z->m); d = [[z->certs[host] retain] autorelease]; pthread_mutex_unlock(&z->m); }
        if (!o || !n || *n < 8) { } else if (!d) ok = no(WE_STATE); else v = (uint64_t)((WINAPI64 void *(*)(uint32_t, const uint8_t *, uint32_t))w64_native_fn("CRYPT32.dll", "CertCreateCertificateContext"))(1, d.bytes, (uint32_t)d.length); }
    else if (k == 88) v = x->opt[88] ? x->opt[88] - 1 : 1; else if (k < OPTIONS) v = x->opt[k]; else ok = no(WE_OPTION);
    drop(x); if (!ok) return 0; if (s) return give(s, o, n); if (!n) return no(WE_PARAM); if (!o || *n < size) { *n = size; return no(WE_SMALL); } memcpy(o, &v, size); *n = size; return 1; } }

/* URL_COMPONENTS: a part is a pointer and a length. No pointer and a length: it is pointed out inside the address. */
typedef struct { uint32_t size; uint16_t *scheme; uint32_t nscheme; int kind; uint16_t *host; uint32_t nhost; uint16_t port; uint16_t *user; uint32_t nuser; uint16_t *pass; uint32_t npass; uint16_t *path; uint32_t npath; uint16_t *extra; uint32_t nextra; } parts;
static int part(const uint16_t *s, const uint16_t *e, uint16_t **p, uint32_t *n, int decode) {
    uint32_t k = (uint32_t)(e - s); if (!*p) { if (*n) { *p = (uint16_t *)s; *n = k; } return 1; } if (!*n) return 1;
    @autoreleasepool { NSString *t = text(s, k); if (decode) t = t.stringByRemovingPercentEncoding ?: t; k = (uint32_t)t.length; if (*n <= k) { *n = k + 1; return no(WE_SMALL); } [t getCharacters:*p range:NSMakeRange(0, k)]; (*p)[k] = 0; *n = k; } return 1; }
H(WinHttpCrackUrl, int, const uint16_t *u, uint32_t n, uint32_t fl, parts *o) {
    if (!u || !o || o->size != sizeof *o) return no(WE_PARAM); if (!n) while (u[n]) n++; const uint16_t *end = u + n, *p = u; while (p < end && *p != ':') p++; if (end - p < 3 || p[1] != '/' || p[2] != '/') return no(WE_SCHEME);
    int kind = 0; { char a[8] = {0}; if (p - u < 8) for (int i = 0; i < p - u; i++) a[i] = (char)(u[i] | 32); kind = !strcmp(a, "http") ? 1 : !strcmp(a, "https") ? 2 : 0; } if (!kind) return no(WE_SCHEME);
    const uint16_t *h = p + 3, *he = h, *at = 0; while (he < end && *he != '/' && *he != '?' && *he != '#') { if (*he == '@') at = he; he++; }
    const uint16_t *us = h, *ue = h, *ps = h, *pe = h; if (at) { ue = us; while (ue < at && *ue != ':') ue++; ps = ue < at ? ue + 1 : at; pe = at; h = at + 1; }
    const uint16_t *c = he; for (const uint16_t *q = h; q < he; q++) if (*q == ':' && !(*h == '[' && memchr(q, ']', (size_t)(he - q) * 2))) { c = q; break; }
    uint32_t port = 0; for (const uint16_t *q = c + 1; q < he; q++) { if (*q < '0' || *q > '9' || (port = port * 10 + *q - '0') > 65535) return no(WE_URL); } if (c == h) return no(WE_URL);
    const uint16_t *x = he; while (x < end && *x != '?' && *x != '#') x++; int split = o->extra || o->nextra, de = (fl & 0x10000000) != 0;
    if (!part(u, p, &o->scheme, &o->nscheme, 0) || !part(h, c, &o->host, &o->nhost, 0) || !part(us, ue, &o->user, &o->nuser, de) || !part(ps, pe, &o->pass, &o->npass, de) || !part(he, split ? x : end, &o->path, &o->npath, de) || !part(x, end, &o->extra, &o->nextra, de)) return 0;
    o->kind = kind; o->port = (uint16_t)(port ? port : kind == 2 ? 443 : 80); return 1; }
H(WinHttpCreateUrl, int, const parts *c, uint32_t fl, uint16_t *o, uint32_t *n) { @autoreleasepool {
    if (!c || !n || c->size != sizeof *c || !c->host) return no(WE_PARAM); NSString *(^t)(uint16_t *, uint32_t) = ^(uint16_t *s, uint32_t k) { return text(s, k ? (int64_t)k : -1); };
    NSMutableString *s = [NSMutableString stringWithFormat:@"%@://", c->scheme ? t(c->scheme, c->nscheme) : c->kind == 2 ? @"https" : @"http"]; if (c->user) { [s appendString:t(c->user, c->nuser)]; if (c->pass) [s appendFormat:@":%@", t(c->pass, c->npass)]; [s appendString:@"@"]; }
    [s appendString:t(c->host, c->nhost)]; if (c->port && c->port != ([s hasPrefix:@"https"] ? 443 : 80)) [s appendFormat:@":%u", c->port]; if (c->path) { NSString *p = t(c->path, c->npath); if (p.length && ![p hasPrefix:@"/"]) [s appendString:@"/"]; [s appendString:p]; } if (c->extra) [s appendString:t(c->extra, c->nextra)];
    uint32_t k = (uint32_t)s.length; if (!o || *n <= k) { *n = k + 1; return no(WE_SMALL); } [s getCharacters:o range:NSMakeRange(0, k)]; o[k] = 0; *n = k; return 1; } }
#endif
