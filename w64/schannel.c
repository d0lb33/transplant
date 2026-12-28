/* Schannel, the TLS that comes with Windows (secur32), on Secure Transport. libcurl uses it in many games' online
   libraries (Epic Online Services). The program moves the bytes itself: it passes in what the server sent and gets back
   what to send, and Secure Transport's read and write functions do the same here.

   A server's certificate is checked with the Mac's or the device's own rules, for the name that the program asked for,
   unless the program says that it checks by itself (cert.c has what it needs for that). Secure Transport ends at TLS 1.2.
   Not here: servers, client certificates, and a new handshake inside a connection. Those fail. */
#include "w64.h"
#include <Security/Security.h>
#include <Security/SecureTransport.h>
#include <arpa/inet.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
int w64_wide(const uint16_t *, char *, int);
void *w64_cert_remote(CFArrayRef certs);          /* cert.c: the CERT_CONTEXT of a server, with a store of what came with it */

#define SEC_E_UNSUPPORTED 0x80090302u
#define SEC_E_INVALID_HANDLE 0x80090301u
#define SEC_E_NOT_FOUND 0x80090305u               /* SEC_E_SECPKG_NOT_FOUND */
#define SEC_E_INVALID_TOKEN 0x80090308u
#define SEC_E_NO_CREDENTIALS 0x8009030eu
#define SEC_E_ALTERED 0x8009030fu
#define SEC_E_INCOMPLETE 0x80090318u
#define SEC_E_SMALL 0x80090321u
#define SEC_E_WRONG_PRINCIPAL 0x80090322u
#define SEC_E_UNTRUSTED_ROOT 0x80090325u
#define SEC_E_ILLEGAL 0x80090326u
#define SEC_E_CERT_UNKNOWN 0x80090327u
#define SEC_E_EXPIRED 0x80090328u
#define SEC_E_ALGORITHM 0x80090331u
#define SEC_I_CONTINUE 0x00090312u
#define SEC_I_CONTEXT_EXPIRED 0x00090317u
enum { B_EMPTY, B_DATA, B_TOKEN, B_MISSING = 4, B_EXTRA, B_TRAILER, B_HEADER, B_ALPN = 18 };
enum { HEADER = 13, TRAILER = 128, RECORD = 16384, WHOLE = 5 + RECORD + 2048 };   /* what surrounds one record at most */

typedef struct { uint64_t lower, upper; } handle;
typedef struct { uint32_t cb, type; uint8_t *pv; } buffer;
typedef struct { uint32_t version, n; buffer *b; } buffers;
_Static_assert(sizeof(buffer) == 16 && offsetof(buffers, b) == 8, "SecBuffer layout");

typedef struct item {
    struct item *next; uint64_t id; int refs, is_conn; pthread_mutex_t m;
    int manual, no_name; SSLProtocol min, max;    /* a credential, and what a connection takes from it */
    SSLContextRef ssl; char host[512]; int done, closing, ended;
    const uint8_t *in; size_t have, used; uint8_t *out; size_t made, room; uint8_t *plain;
} item;
static item *g_items; static uint64_t g_next = 1; static pthread_mutex_t g_m = PTHREAD_MUTEX_INITIALIZER;
#define MAGIC 0x6c6e6e6168637373ull

static item *item_new(int is_conn, handle *h) {
    item *i = calloc(1, sizeof *i); if (!i) return 0; pthread_mutex_init(&i->m, 0); i->is_conn = is_conn; i->refs = 2;   /* the list's and the caller's */
    pthread_mutex_lock(&g_m); i->id = g_next++; i->next = g_items; g_items = i; pthread_mutex_unlock(&g_m); h->lower = i->id; h->upper = MAGIC; return i; }
static item *item_of(const handle *h, int is_conn) {
    item *i = 0; if (!h || h->upper != MAGIC) return 0; pthread_mutex_lock(&g_m);
    for (i = g_items; i && !(i->id == h->lower && i->is_conn == is_conn); ) i = i->next; if (i) i->refs++; pthread_mutex_unlock(&g_m); return i; }
static void item_done(item *i) {
    if (!i) return; pthread_mutex_lock(&g_m); int r = --i->refs; pthread_mutex_unlock(&g_m); if (r) return;
    if (i->ssl) CFRelease(i->ssl); free(i->out); free(i->plain); pthread_mutex_destroy(&i->m); free(i); }
static uint32_t item_drop(const handle *h, int is_conn) {
    item *i = item_of(h, is_conn); if (!i) return SEC_E_INVALID_HANDLE; int mine = 0; pthread_mutex_lock(&g_m);
    for (item **p = &g_items; *p; p = &(*p)->next) if (*p == i) { *p = i->next; mine = 1; break; }
    pthread_mutex_unlock(&g_m); if (mine) item_done(i); item_done(i); return 0; }

static OSStatus get(SSLConnectionRef c, void *to, size_t *n) {
    item *i = (item *)c; size_t want = *n, k = i->have - i->used; if (k > want) k = want;
    memcpy(to, i->in + i->used, k); i->used += k; *n = k; return k == want ? noErr : errSSLWouldBlock; }
static OSStatus put(SSLConnectionRef c, const void *from, size_t *n) {
    item *i = (item *)c; if (i->made + *n > i->room) { size_t r = (i->made + *n) * 2; uint8_t *q = realloc(i->out, r); if (!q) { *n = 0; return errSecAllocate; } i->out = q; i->room = r; }
    memcpy(i->out + i->made, from, *n); i->made += *n; return noErr; }
/* the length of the TLS record at p: 0 not all of it is there, -1 it is none */
static long record_at(const uint8_t *p, size_t n) {
    if (n && (p[0] < 20 || p[0] > 23)) return -1; if (n > 1 && p[1] != 3) return -1; if (n < 5) return 0;
    size_t k = 5 + (p[3] << 8 | p[4]); return k > WHOLE ? -1 : k > n ? 0 : (long)k; }
static uint32_t failure(OSStatus s) {
    switch (s) {
    case errSSLBadRecordMac: case errSSLDecryptionFail: case errSSLPeerBadRecordMac: return SEC_E_ALTERED;
    case errSSLNegotiation: case errSSLPeerProtocolVersion: case errSSLPeerHandshakeFail: case errSSLPeerInsufficientSecurity: return SEC_E_ALGORITHM;
    case errSSLPeerUnknownCA: return SEC_E_UNTRUSTED_ROOT; case errSSLPeerCertExpired: return SEC_E_EXPIRED;
    case errSSLPeerCertUnknown: case errSSLPeerBadCert: case errSSLPeerUnsupportedCert: case errSSLPeerCertRevoked: return SEC_E_CERT_UNKNOWN;
    default: return SEC_E_ILLEGAL; } }

/* the system's answer about the server's certificate, for the name that the program connects to */
static uint32_t checked(item *c) {
    if (!c->host[0] && !c->no_name) return SEC_E_WRONG_PRINCIPAL;
    SecTrustRef t = 0; if (SSLCopyPeerTrust(c->ssl, &t) || !t) return SEC_E_CERT_UNKNOWN;
    CFStringRef h = c->no_name ? 0 : CFStringCreateWithCString(0, c->host, kCFStringEncodingUTF8); uint32_t r = SEC_E_CERT_UNKNOWN;
    SecPolicyRef pol = h || c->no_name ? SecPolicyCreateSSL(true, h) : 0;
    if (pol && !SecTrustSetPolicies(t, pol)) {
        CFErrorRef e = 0; if (SecTrustEvaluateWithError(t, &e)) r = 0;
        else { CFIndex k = e ? CFErrorGetCode(e) : 0; static _Atomic int said; if (said++ < 10) fprintf(stderr, "w64: schannel: a server's certificate was refused (%ld)\n", (long)k);
            r = k == errSecHostNameMismatch ? SEC_E_WRONG_PRINCIPAL : k == errSecCertificateExpired || k == errSecCertificateNotValidYet ? SEC_E_EXPIRED
              : k == errSecNotTrusted || k == errSecCreateChainFailed ? SEC_E_UNTRUSTED_ROOT : SEC_E_CERT_UNKNOWN; }
        if (e) CFRelease(e); }
    if (pol) CFRelease(pol); if (h) CFRelease(h); CFRelease(t); return r; }

static int schannel_name(const char *p) { return p && (!strcasecmp(p, "Microsoft Unified Security Protocol Provider") || !strcasecmp(p, "Schannel")); }
/* SCHANNEL_CRED (version 4) and SCH_CREDENTIALS (version 5) */
static uint32_t acquire(const char *pkg, uint32_t use, const uint8_t *d, handle *out, uint64_t *expiry) {
    if (!schannel_name(pkg)) return SEC_E_NOT_FOUND; if (!out) return SEC_E_INVALID_HANDLE; if (use != 2) return SEC_E_UNSUPPORTED;
    uint32_t flags = 0, certs = 0, on = 0; const uint32_t *w = (const void *)d;
    if (d && w[0] == 4) { certs = w[1]; on = w[14]; flags = w[18]; }
    else if (d && w[0] == 5) { certs = w[2]; flags = w[13]; const uint32_t *t = *(const uint32_t *const *)(d + 64); if (w[14] && t) { on = ~t[4] & 0x2a80; if (!on) return SEC_E_ALGORITHM; } }
    else if (d) return SEC_E_UNSUPPORTED;
    if (certs) return SEC_E_NO_CREDENTIALS;
    SSLProtocol min = kTLSProtocol12, max = kTLSProtocol12;
    if (on) { if (!(on & 0xa80)) return SEC_E_ALGORITHM; min = on & 0x80 ? kTLSProtocol1 : on & 0x200 ? kTLSProtocol11 : kTLSProtocol12; max = on & 0x800 ? kTLSProtocol12 : on & 0x200 ? kTLSProtocol11 : kTLSProtocol1; }
    item *i = item_new(0, out); if (!i) return 0x80090300u;
    i->manual = (flags & 8) != 0; i->no_name = (flags & 4) != 0; i->min = min; i->max = max; item_done(i); if (expiry) *expiry = 0x7fffffffffffffffull; return 0; }
W64(secur32, AcquireCredentialsHandleA, uint32_t, const char *who, const char *pkg, uint32_t use, void *luid, const void *d, void *key, void *arg, handle *out, uint64_t *expiry) { return acquire(pkg, use, d, out, expiry); }
W64(secur32, AcquireCredentialsHandleW, uint32_t, const uint16_t *who, const uint16_t *pkg, uint32_t use, void *luid, const void *d, void *key, void *arg, handle *out, uint64_t *expiry) { char b[128]; return acquire(pkg && w64_wide(pkg, b, sizeof b) ? b : 0, use, d, out, expiry); }
W64(secur32, FreeCredentialsHandle, uint32_t, const handle *h) { return item_drop(h, 0); }
W64(secur32, DeleteSecurityContext, uint32_t, const handle *h) { return item_drop(h, 1); }
W64(secur32, FreeContextBuffer, uint32_t, void *p) { free(p); return 0; }

static buffer *find(buffers *d, uint32_t type) { for (uint32_t i = 0; d && d->b && i < d->n; i++) if ((d->b[i].type & 0x0fffffff) == type) return &d->b[i]; return 0; }
static void offer(SSLContextRef s, const buffer *b) {   /* SEC_APPLICATION_PROTOCOLS: size, then lists of type, length and names */
    if (!b || !b->pv || b->cb < 10) return; const uint8_t *p = b->pv; uint32_t type; uint16_t n; memcpy(&type, p + 4, 4); memcpy(&n, p + 8, 2); if (type != 2 || n > b->cb - 10) return;
    CFMutableArrayRef a = CFArrayCreateMutable(0, 0, &kCFTypeArrayCallBacks);
    for (uint32_t i = 0; i < n && p[10 + i] && i + 1 + p[10 + i] <= n; i += 1 + p[10 + i]) { CFStringRef t = CFStringCreateWithBytes(0, p + 11 + i, p[10 + i], kCFStringEncodingISOLatin1, false); if (t) { CFArrayAppendValue(a, t); CFRelease(t); } }
    if (CFArrayGetCount(a)) SSLSetALPNProtocols(s, a); CFRelease(a); }
static uint32_t shake(item *c) {
    for (;;) { OSStatus s = SSLHandshake(c->ssl);
        if (s == errSSLWouldBlock) return SEC_I_CONTINUE;
        if (s == noErr) { c->done = 1; return 0; }
        if (s != errSSLPeerAuthCompleted) return failure(s);
        uint32_t r = c->manual ? 0 : checked(c); if (r) return r; } }
static uint32_t initialize(const handle *cred, const handle *old, const char *host, uint32_t req, buffers *in, handle *new, buffers *out, uint32_t *attr, uint64_t *expiry) {
    item *c = 0; uint32_t r; buffer *tok = find(out, B_TOKEN);
    if (!tok && (tok = find(out, B_EMPTY))) tok->type = B_TOKEN;    /* libcurl passes an empty one for the first message and for the last */
    if (attr) *attr = req & 0x0009c19cu;                /* what is done of what was asked, with the program's own credentials (0x80) and check (0x80000) too: libcurl ends the connection when this is not all it asked for */
    if (expiry) *expiry = 0x7fffffffffffffffull;
    if (!old || (!old->lower && !old->upper)) {
        item *k = item_of(cred, 0); if (!k || !new) { item_done(k); return SEC_E_INVALID_HANDLE; }
        c = item_new(1, new); if (!c) { item_done(k); return 0x80090300u; }
        c->manual = k->manual || (req & 0x80000); c->no_name = k->no_name; c->min = k->min; c->max = k->max; item_done(k);
        if (host) { size_t n = strlen(host); if (n >= sizeof c->host) n = 0; memcpy(c->host, host, n); if (n && c->host[n - 1] == '.') c->host[n - 1] = 0; }
        uint8_t ip[16]; c->ssl = SSLCreateContext(0, kSSLClientSide, kSSLStreamType); int name = c->host[0] && !inet_pton(AF_INET, c->host, ip) && !inet_pton(AF_INET6, c->host, ip);
        if (!c->ssl || SSLSetIOFuncs(c->ssl, get, put) || SSLSetConnection(c->ssl, c) || SSLSetProtocolVersionMin(c->ssl, c->min) || SSLSetProtocolVersionMax(c->ssl, c->max)
            || SSLSetSessionOption(c->ssl, kSSLSessionOptionBreakOnServerAuth, true) || (name && SSLSetPeerDomainName(c->ssl, c->host, strlen(c->host)))) { item_drop(new, 1); item_done(c); new->lower = new->upper = 0; return SEC_E_UNSUPPORTED; }
        offer(c->ssl, find(in, B_ALPN)); pthread_mutex_lock(&c->m); c->made = 0; r = shake(c);
    } else {
        if (!(c = item_of(old, 1))) return SEC_E_INVALID_HANDLE; if (new) *new = *old; pthread_mutex_lock(&c->m); c->made = 0;
        if (c->ended) r = SEC_E_ILLEGAL;
        else if (c->closing) { SSLClose(c->ssl); c->ended = 1; r = 0; }
        else if (c->done) r = SEC_E_UNSUPPORTED;
        else { buffer *b = find(in, B_TOKEN), *rest = in && in->n > 1 ? &in->b[b == in->b] : 0; size_t whole = 0; long k = 0; r = 0;
            if (!b || (b->cb && !b->pv)) r = SEC_E_INVALID_TOKEN;
            else { while ((k = record_at(b->pv + whole, b->cb - whole)) > 0) whole += k; if (!whole) r = k < 0 ? SEC_E_INVALID_TOKEN : SEC_E_INCOMPLETE; }
            if (!r) { c->in = b->pv; c->have = whole; c->used = 0; r = shake(c); size_t left = b->cb - c->used; c->in = 0; c->have = c->used = 0;
                if (!(r >> 31) && left && rest) { rest->type = B_EXTRA; rest->cb = (uint32_t)left; } }
            else if (r == SEC_E_INCOMPLETE && rest) { rest->type = B_MISSING; rest->cb = b->cb >= 5 ? 5 + (b->pv[3] << 8 | b->pv[4]) - b->cb : 5 - b->cb; } } }
    if ((r >> 31) && r != SEC_E_INCOMPLETE) { c->ended = 1; c->made = 0; }
    if (tok) { uint32_t room = tok->cb; tok->cb = 0;
        if (c->made && (req & 0x100)) { if ((tok->pv = malloc(c->made))) { memcpy(tok->pv, c->out, c->made); tok->cb = (uint32_t)c->made; } else r = 0x80090300u; }
        else if (c->made && tok->pv && room >= c->made) { memcpy(tok->pv, c->out, c->made); tok->cb = (uint32_t)c->made; }
        else if (c->made) { r = SEC_E_SMALL; c->ended = 1; }
        else if (req & 0x100) tok->pv = 0; }
    c->made = 0; pthread_mutex_unlock(&c->m);
    if ((r >> 31) && (!old || (!old->lower && !old->upper))) { item_drop(new, 1); new->lower = new->upper = 0; }
    item_done(c); return r; }
W64(secur32, InitializeSecurityContextA, uint32_t, const handle *cred, const handle *old, const char *host, uint32_t req, uint32_t r1, uint32_t rep, buffers *in, uint32_t r2, handle *new, buffers *out, uint32_t *attr, uint64_t *expiry) { return initialize(cred, old, host, req, in, new, out, attr, expiry); }
W64(secur32, InitializeSecurityContextW, uint32_t, const handle *cred, const handle *old, const uint16_t *host, uint32_t req, uint32_t r1, uint32_t rep, buffers *in, uint32_t r2, handle *new, buffers *out, uint32_t *attr, uint64_t *expiry) { char b[512]; return initialize(cred, old, host && w64_wide(host, b, sizeof b) ? b : 0, req, in, new, out, attr, expiry); }
W64(secur32, ApplyControlToken, uint32_t, const handle *h, buffers *in) {
    item *c = item_of(h, 1); if (!c) return SEC_E_INVALID_HANDLE; buffer *b = find(in, B_TOKEN); uint32_t what = 0, r = SEC_E_UNSUPPORTED; if (b && b->pv && b->cb >= 4) memcpy(&what, b->pv, 4);
    if (what == 1) { pthread_mutex_lock(&c->m); c->closing = 1; pthread_mutex_unlock(&c->m); r = 0; } item_done(c); return r; }   /* SCHANNEL_SHUTDOWN: the next call has the message to send */

W64(secur32, EncryptMessage, uint32_t, const handle *h, uint32_t qop, buffers *d, uint32_t seq) {
    item *c = item_of(h, 1); if (!c) return SEC_E_INVALID_HANDLE; buffer *head = find(d, B_HEADER), *data = find(d, B_DATA), *tail = find(d, B_TRAILER); uint32_t r = 0; pthread_mutex_lock(&c->m);
    if (!c->done || c->ended) r = SEC_I_CONTEXT_EXPIRED; else if (!head || !data || !tail || !head->pv || !tail->pv || (data->cb && !data->pv)) r = SEC_E_INVALID_TOKEN; else if (head->cb < HEADER || data->cb > RECORD) r = SEC_E_SMALL;
    else { size_t did = 0; c->made = 0; OSStatus s = data->cb ? SSLWrite(c->ssl, data->pv, data->cb, &did) : noErr; size_t n = data->cb;
        if (s || did != n) { r = failure(s); c->ended = 1; }
        else if (!n) { head->cb = tail->cb = 0; }                /* no empty records */
        else if (c->made < HEADER + n || c->made - HEADER - n > tail->cb) { r = SEC_E_SMALL; c->ended = 1; }
        else { memcpy(head->pv, c->out, HEADER); head->cb = HEADER; memcpy(data->pv, c->out + HEADER, n); tail->cb = (uint32_t)(c->made - HEADER - n); memcpy(tail->pv, c->out + HEADER + n, tail->cb); } }
    c->made = 0; pthread_mutex_unlock(&c->m); item_done(c); return r; }
/* One record, in place. The four buffers become its header, its text, its trailer and what comes after it */
W64(secur32, DecryptMessage, uint32_t, const handle *h, buffers *d, uint32_t seq, uint32_t *qop) {
    item *c = item_of(h, 1); if (!c) return SEC_E_INVALID_HANDLE; buffer *b = find(d, B_DATA); uint32_t r = 0; if (qop) *qop = 0; pthread_mutex_lock(&c->m);
    if (!c->done || (c->ended && !c->closing)) r = SEC_I_CONTEXT_EXPIRED; else if (!b || (b->cb && !b->pv) || d->n < 4 || b != d->b) r = SEC_E_INVALID_TOKEN;
    else { uint8_t *p = b->pv; uint32_t all = b->cb; long k = record_at(p, all);
        if (k == 0) { r = SEC_E_INCOMPLETE; d->b[1].type = B_MISSING; d->b[1].cb = all >= 5 ? 5 + (p[3] << 8 | p[4]) - all : 5 - all; }
        else if (k < 0 || p[0] == 22 || (!c->plain && !(c->plain = malloc(WHOLE)))) { r = SEC_E_ILLEGAL; c->ended = 1; }
        else { size_t n = 0; c->in = p; c->have = k; c->used = 0; OSStatus s = SSLRead(c->ssl, c->plain, WHOLE, &n); c->in = 0; c->have = c->used = 0;
            if (s == errSSLClosedGraceful) r = SEC_I_CONTEXT_EXPIRED; else if (s && s != errSSLWouldBlock) { r = failure(s); c->ended = 1; }
            else if (n && n + HEADER > (size_t)k) { r = SEC_E_ILLEGAL; c->ended = 1; }
            if (!(r >> 31)) { uint32_t at = n ? HEADER : 5; memcpy(p + at, c->plain, n);
                d->b[0] = (buffer){at, B_HEADER, p}; d->b[1] = (buffer){(uint32_t)n, B_DATA, p + at}; d->b[2] = (buffer){(uint32_t)(k - at - n), B_TRAILER, p + at + n};
                d->b[3] = all > k ? (buffer){(uint32_t)(all - k), B_EXTRA, p + k} : (buffer){0, B_EMPTY, 0}; } } }
    c->made = 0; pthread_mutex_unlock(&c->m); item_done(c); return r; }

static int strong(SSLCipherSuite s) {   /* 256-bit keys */
    static const uint16_t v[] = {0x35, 0x39, 0x3d, 0x6b, 0x9d, 0x9f, 0xc00a, 0xc014, 0xc024, 0xc028, 0xc02c, 0xc030, 0xcca8, 0xcca9, 0xccaa};
    for (size_t i = 0; i < sizeof v / sizeof *v; i++) if (v[i] == s) return 1; return 0; }
static uint32_t query(const handle *h, uint32_t what, void *o) {
    item *c = item_of(h, 1); if (!c) return SEC_E_INVALID_HANDLE; uint32_t *w = o, r = 0; pthread_mutex_lock(&c->m);
    if (!o) r = SEC_E_INVALID_TOKEN;
    else if (what == 0) { w[0] = 24576; w[1] = 0; w[2] = 1; w[3] = HEADER + TRAILER; }
    else if (what == 4) { w[0] = HEADER; w[1] = TRAILER; w[2] = RECORD; w[3] = 4; w[4] = 1; }
    else if (what == 0x53) { SecTrustRef t = 0; CFArrayRef a = 0; *(void **)o = 0; if (!SSLCopyPeerTrust(c->ssl, &t) && t) { a = SecTrustCopyCertificateChain(t); CFRelease(t); } if (a) { *(void **)o = w64_cert_remote(a); CFRelease(a); } if (!*(void **)o) r = SEC_E_NO_CREDENTIALS; }
    else if (what == 0x5a) { SSLProtocol v = 0; SSLCipherSuite s = 0; SSLGetNegotiatedProtocolVersion(c->ssl, &v); SSLGetNegotiatedCipher(c->ssl, &s); int small = !strong(s);
        w[0] = v == kTLSProtocol12 ? 0x800 : v == kTLSProtocol11 ? 0x200 : 0x80; w[1] = small ? 0x660e : 0x6610; w[2] = small ? 128 : 256; w[3] = 0x800c; w[4] = 256; w[5] = 0xae06; w[6] = 256; }
    else if (what == 35) { memset(o, 0, 268); CFArrayRef a = 0; char n[256]; if (!SSLCopyALPNProtocols(c->ssl, &a) && a && CFArrayGetCount(a) && CFStringGetCString(CFArrayGetValueAtIndex(a, 0), n, sizeof n, kCFStringEncodingISOLatin1)) { w[0] = 1; w[1] = 2; ((uint8_t *)o)[8] = (uint8_t)strlen(n); memcpy((uint8_t *)o + 9, n, strlen(n)); } if (a) CFRelease(a); }
    else r = SEC_E_UNSUPPORTED;
    pthread_mutex_unlock(&c->m); item_done(c); return r; }
W64(secur32, QueryContextAttributesA, uint32_t, const handle *h, uint32_t what, void *o) { return query(h, what, o); }
W64(secur32, QueryContextAttributesW, uint32_t, const handle *h, uint32_t what, void *o) { return query(h, what, o); }
/* SecPkgInfo: capabilities, version, id, the largest token, name and comment. FreeContextBuffer frees it whole */
static uint32_t package(const char *p, int wide, void **o) {
    if (!schannel_name(p) || !o) return SEC_E_NOT_FOUND; static const char nm[] = "Microsoft Unified Security Protocol Provider"; uint8_t *q = calloc(1, 32 + 2 * sizeof nm); if (!q) return 0x80090300u;
    *(uint32_t *)q = 0x107b3; *(uint16_t *)(q + 4) = 1; *(uint16_t *)(q + 6) = 14; *(uint32_t *)(q + 8) = 24576; *(void **)(q + 16) = *(void **)(q + 24) = q + 32;
    for (size_t i = 0; i < sizeof nm; i++) if (wide) ((uint16_t *)(q + 32))[i] = nm[i]; else q[32 + i] = nm[i]; *o = q; return 0; }
W64(secur32, QuerySecurityPackageInfoA, uint32_t, const char *p, void **o) { return package(p, 0, o); }
W64(secur32, QuerySecurityPackageInfoW, uint32_t, const uint16_t *p, void **o) { char b[128]; return package(p && w64_wide(p, b, sizeof b) ? b : 0, 1, o); }

/* SecurityFunctionTable: its version, then the functions in the order of sspi.h */
static WINAPI64 uint32_t absent(void) { return SEC_E_UNSUPPORTED; }
#define TABLE(X) static void *t[34]; static pthread_mutex_t m = PTHREAD_MUTEX_INITIALIZER; pthread_mutex_lock(&m); if (!t[0]) { for (int i = 1; i < 34; i++) t[i] = (void *)absent; \
    t[3] = (void *)w_secur32_AcquireCredentialsHandle##X; t[4] = (void *)w_secur32_FreeCredentialsHandle; t[6] = (void *)w_secur32_InitializeSecurityContext##X; t[9] = (void *)w_secur32_DeleteSecurityContext; \
    t[10] = (void *)w_secur32_ApplyControlToken; t[11] = (void *)w_secur32_QueryContextAttributes##X; t[16] = (void *)w_secur32_FreeContextBuffer; t[17] = (void *)w_secur32_QuerySecurityPackageInfo##X; \
    t[25] = (void *)w_secur32_EncryptMessage; t[26] = (void *)w_secur32_DecryptMessage; t[0] = (void *)1; } pthread_mutex_unlock(&m); return t;
W64(secur32, InitSecurityInterfaceA, void *, void) { TABLE(A) }
W64(secur32, InitSecurityInterfaceW, void *, void) { TABLE(W) }
