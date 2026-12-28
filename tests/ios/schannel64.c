// A client of w64/schannel.c, as libcurl is one: it gets the functions from InitSecurityInterfaceA and moves the bytes itself.
#include <Security/Security.h>
static CFMutableArrayRef test_roots;     /* what the system trusts in this program: only the test's own root, or its usual ones */
static bool test_trust(SecTrustRef t, CFErrorRef *e) { if (test_roots) { SecTrustSetAnchorCertificates(t, test_roots); SecTrustSetAnchorCertificatesOnly(t, true); } return SecTrustEvaluateWithError(t, e); }
#define SecTrustEvaluateWithError test_trust
#include "../../w64/schannel.c"
#undef SecTrustEvaluateWithError
#include <assert.h>
#include <netdb.h>
#include <sys/socket.h>
#include <unistd.h>
static uint8_t teb[0x100]; uint8_t *w64_teb(void) { return teb; }
int w64_wide(const uint16_t *w, char *o, int n) { int i = 0; for (; w[i] && i < n - 1; i++) o[i] = (char)w[i]; o[i] = 0; return i + 1; }
static WINAPI64 void *local(uint32_t f, uint64_t n) { return malloc(n); } void *w64_native_fn(const char *d, const char *n) { return (void *)local; }
typedef struct { uint32_t cb; const uint8_t *pb; } blob; typedef struct { uint32_t enc; uint8_t *pb; uint32_t cb; void *info, *store; } cert;
extern const w64_native nat0[] __asm("section$start$__DATA$w64nat"), nat1[] __asm("section$end$__DATA$w64nat");
static void *fn(const char *n) { for (const w64_native *k = nat0; k < nat1; k++) if (!strcmp(k->name, n)) return k->fn; printf("no %s\n", n); exit(9); }
#define F(ret, nm, ...) ((ret (*)(__VA_ARGS__))fn(#nm))
static void **T; static handle cred, ctx; static int fd, piece; static uint8_t in[1 << 17]; static uint32_t have;
static uint32_t acq(uint32_t flags, uint32_t protocols) { uint32_t c[20] = {4}; c[14] = protocols; c[18] = flags; uint64_t x; return ((uint32_t (*)(const char *, const char *, uint32_t, void *, void *, void *, void *, handle *, uint64_t *))T[3])(0, "Microsoft Unified Security Protocol Provider", 2, 0, c, 0, 0, &cred, &x); }
static uint32_t isc(int first, const char *host, buffers *i, buffers *o) { uint32_t a = 0, q = 0x819c; uint64_t x; uint32_t r = ((uint32_t (*)(handle *, handle *, const char *, uint32_t, uint32_t, uint32_t, buffers *, uint32_t, handle *, buffers *, uint32_t *, uint64_t *))T[6])(&cred, first ? 0 : &ctx, host, q, 0, 0, i, 0, &ctx, o, &a, &x); assert(a == q); /* libcurl ends the connection otherwise */ return r; }
static void all(const void *p, uint32_t n) { while (n) { ssize_t k = write(fd, p, n); if (k <= 0) return; p = (char *)p + k; n -= k; } }
static int more(void) { ssize_t k = read(fd, in + have, piece ? piece : sizeof in - have); if (k <= 0) return 0; have += k; return 1; }
static uint32_t hello(const char *host) {
    have = 0; uint8_t alpn[] = {15, 0, 0, 0, 2, 0, 0, 0, 9, 0, 8, 'h', 't', 't', 'p', '/', '1', '.', '1'}; alpn[0] = sizeof alpn - 4;
    buffer a = {sizeof alpn, B_ALPN, alpn}, o = {0, B_EMPTY, 0}; buffers ia = {0, 1, &a}, od = {0, 1, &o}; uint32_t r = isc(1, host, &ia, &od); if (r != SEC_I_CONTINUE) return r; assert(o.cb && o.type == B_TOKEN); all(o.pv, o.cb); ((uint32_t (*)(void *))T[16])(o.pv);
    for (int need = 1;;) {
        if (need && !more()) return 1; buffer i[2] = {{have, B_TOKEN, in}, {0, B_EMPTY, 0}}, u[3] = {{0, B_TOKEN, 0}, {0, 17, 0}, {0, B_EMPTY, 0}}; buffers id = {0, 2, i}, ud = {0, 3, u};
        r = isc(0, host, &id, &ud); need = 1; if (r == SEC_E_INCOMPLETE) { assert(i[1].type == B_MISSING && i[1].cb); continue; } if (r >> 31) return r;
        if (u[0].cb) { all(u[0].pv, u[0].cb); ((uint32_t (*)(void *))T[16])(u[0].pv); }
        if (i[1].type == B_EXTRA) { memmove(in, in + have - i[1].cb, i[1].cb); have = i[1].cb; need = 0; } else have = 0;
        if (!r) return 0; if (!have) need = 1; } }
static uint32_t query_(uint32_t w, void *o) { return ((uint32_t (*)(handle *, uint32_t, void *))T[11])(&ctx, w, o); }
static void say(const uint8_t *p, uint32_t n) {
    uint32_t z[5]; assert(!query_(4, z)); uint8_t *m = malloc(z[0] + z[1] + z[2]);
    while (n) { uint32_t k = n < z[2] ? n : z[2]; memcpy(m + z[0], p, k); buffer b[4] = {{z[0], B_HEADER, m}, {k, B_DATA, m + z[0]}, {z[1], B_TRAILER, m + z[0] + k}, {0, 0, 0}}; buffers d = {0, 4, b};
        assert(!((uint32_t (*)(handle *, uint32_t, buffers *, uint32_t))T[25])(&ctx, 0, &d, 0)); all(m, b[0].cb + b[1].cb + b[2].cb); p += k; n -= k; } free(m); }
static uint32_t hear(uint8_t *to, uint32_t n, uint32_t *got, int spoil) {   /* until n bytes, or something else */
    *got = 0; for (;;) { buffer b[4] = {{have, B_DATA, in}}; buffers d = {0, 4, b}; if (spoil && have > 40) in[30] ^= 1; uint32_t r = have ? ((uint32_t (*)(handle *, buffers *, uint32_t, uint32_t *))T[26])(&ctx, &d, 0, 0) : SEC_E_INCOMPLETE;
        if (r == SEC_E_INCOMPLETE) { if (*got >= n) return 0; if (!more()) return 1; continue; } if (r) return r;
        assert(b[1].type == B_DATA && *got + b[1].cb <= n); memcpy(to + *got, b[1].pv, b[1].cb); *got += b[1].cb;
        if (b[3].type == B_EXTRA) { memmove(in, b[3].pv, b[3].cb); have = b[3].cb; } else have = 0; if (*got == n) return 0; } }
static int dial(const char *h, const char *port) { struct addrinfo k = {.ai_socktype = SOCK_STREAM}, *a; assert(!getaddrinfo(h, port, &k, &a)); fd = socket(a->ai_family, SOCK_STREAM, 0); int r = connect(fd, a->ai_addr, a->ai_addrlen); freeaddrinfo(a); return !r; }
static void leave(void) { ((uint32_t (*)(handle *))T[9])(&ctx); ((uint32_t (*)(handle *))T[4])(&cred); close(fd); }
/* libcurl's own check: a chain to the program's own roots only, then the names */
static uint32_t own_check(const char *pem, const char *host) {
    cert *s = 0, *r = 0; blob b = {(uint32_t)strlen(pem), (const uint8_t *)pem}; assert(!query_(0x53, &s) && s->store);
    assert(F(int, CryptQueryObject, uint32_t, blob *, uint32_t, uint32_t, uint32_t, void *, void *, void *, void *, void *, cert **)(2, &b, 2, 14, 0, 0, 0, 0, 0, 0, &r));
    void *st = F(void *, CertOpenStore, uintptr_t, uint32_t, void *, uint32_t, void *)(2, 0, 0, 0, 0), *en = 0, *ch = 0; assert(F(int, CertAddCertificateContextToStore, void *, cert *, uint32_t, void *)(st, r, 4, 0));
    uint8_t cfg[88] = {88}; *(void **)(cfg + 64) = st; assert(F(int, CertCreateCertificateChainEngine, void *, void **)(cfg, &en)); F(int, CertCloseStore, void *, uint32_t)(st, 0); uint32_t para[8] = {16};
    assert(F(int, CertGetCertificateChain, void *, cert *, void *, void *, void *, uint32_t, void *, void **)(en, s, 0, s->store, para, 0, 0, &ch)); uint32_t bad = ((uint32_t *)ch)[1];
    uint16_t names[256]; uint32_t n = F(uint32_t, CertGetNameStringW, cert *, uint32_t, uint32_t, void *, uint16_t *, uint32_t)(s, 6, 0x10002, 0, names, 256); int same = 0; assert(n && !names[n - 1]);
    assert(F(uint32_t, CertGetNameStringW, cert *, uint32_t, uint32_t, void *, uint16_t *, uint32_t)(s, 6, 0x10002, 0, 0, 0) == n);
    for (uint16_t *p = names; *p; ) { char t[128]; int k = w64_wide(p, t, 128); same |= !strcasecmp(t, host); p += k; }
    uint8_t *info = s->info; uint32_t *x = F(uint32_t *, CertFindExtension, const char *, uint32_t, void *)("2.5.29.17", *(uint32_t *)(info + 192), *(void **)(info + 200)); assert(x); blob *v = (blob *)(x + 4); uint8_t *alt = 0; uint32_t an;   /* the older way */
    assert(F(int, CryptDecodeObjectEx, uint32_t, uintptr_t, const uint8_t *, uint32_t, uint32_t, void *, void *, uint32_t *)(1, 12, v->pb, v->cb, 0x8000, 0, &alt, &an)); int found = 0; uint32_t *e = *(uint32_t **)(alt + 8);
    for (uint32_t i = 0; i < *(uint32_t *)alt; i++, e += 6) if (e[0] == 3) { char t[128]; w64_wide(*(uint16_t **)(e + 2), t, 128); found |= !strcasecmp(t, host); } assert(found == same); free(alt);
    for (uint32_t k = 0; k < v->cb; k++) { uint32_t sz = 0; F(int, CryptDecodeObjectEx, uint32_t, uintptr_t, const uint8_t *, uint32_t, uint32_t, void *, void *, uint32_t *)(1, 12, v->pb, k, 0, 0, 0, &sz); }   /* cut short: no reading past the end */
    F(void, CertFreeCertificateChain, void *)(ch); F(void, CertFreeCertificateChainEngine, void *)(en); F(int, CertFreeCertificateContext, void *)(r); F(int, CertFreeCertificateContext, void *)(s); return bad | (same ? 0 : 0x80000000); }
int main(int c, char **v) {   /* how port host ca.pem [how the server is asked] */
    T = F(void **, InitSecurityInterfaceA, void)(); const char *how = v[1], *host = v[3]; static char pem[20000]; int man = strstr(how, "own") != 0; if (*v[4]) { FILE *f = fopen(v[4], "r"); fread(pem, 1, sizeof pem - 1, f); fclose(f); }
    if (*v[4] && !man) { static uint8_t der_[8192]; uint32_t n = sizeof der_; assert(F(int, CryptStringToBinaryA, const char *, uint32_t, uint32_t, void *, uint32_t *, void *, void *)(pem, 0, 0, der_, &n, 0, 0)); CFDataRef d = CFDataCreate(0, der_, n); SecCertificateRef s = SecCertificateCreateWithData(0, d); test_roots = CFArrayCreateMutable(0, 0, &kCFTypeArrayCallBacks); CFArrayAppendValue(test_roots, s); }
    piece = strstr(how, "bits") ? 7 : 0; assert(dial(c > 5 ? v[5] : host, v[2])); assert(!acq(man ? 0x18 : 0x30, strstr(how, "old") ? 0x80 : 0));
    uint32_t r = hello(host), got; if (r) { printf("%08x\n", r); return 0; } if (man) { r = own_check(pem, host); if (r) { printf("own %08x\n", r); leave(); return 0; } }
    uint32_t info[7]; uint8_t ap[268]; assert(!query_(0x5a, info) && !query_(35, ap));
    if (strstr(how, "web")) { char q[600]; snprintf(q, sizeof q, "HEAD / HTTP/1.1\r\nHost: %s\r\nConnection: close\r\n\r\n", host); say((uint8_t *)q, (uint32_t)strlen(q)); uint8_t a[12]; for (got = 0; have < 60 && more(); ) {} buffer b[4] = {{have, B_DATA, in}}; buffers d = {0, 4, b}; r = ((uint32_t (*)(handle *, buffers *, uint32_t, uint32_t *))T[26])(&ctx, &d, 0, 0); printf("%08x %.8s tls %x, %u bits, %.*s\n", r, r ? "" : (char *)b[1].pv, info[0], info[2], ap[8], ap + 9); return 0; }
    assert(ap[0] == 1 && ap[8] == 8 && !memcmp(ap + 9, "http/1.1", 8));
    if (strstr(how, "spoil")) { static uint8_t m[100] = {1}, o[100]; say(m, 100); r = hear(o, 100, &got, 1); buffer b[4] = {{have, B_DATA, in}}; buffers d = {0, 4, b}; uint32_t r2 = ((uint32_t (*)(handle *, buffers *, uint32_t, uint32_t *))T[26])(&ctx, &d, 0, 0); printf("%08x %08x %u\n", r, r2, got); return 0; }
    uint32_t sizes[] = {1, 100, 16384, 16385, piece ? 50000 : 1 << 20}; uint8_t *m = malloc(1 << 20), *o = malloc(1 << 20); for (int i = 0; i < 1 << 20; i++) m[i] = (uint8_t)(i * 31 >> 3);
    for (int i = 0; i < 5; i++) { for (uint32_t at = 0; at < sizes[i]; ) { uint32_t k = sizes[i] - at; if (k > 32768) k = 32768; say(m + at, k); assert(!hear(o + at, k, &got, 0) && got == k); at += k; } assert(!memcmp(m, o, sizes[i])); }
    uint32_t bye = 1; buffer t = {4, B_TOKEN, (uint8_t *)&bye}; buffers td = {0, 1, &t}; assert(!((uint32_t (*)(handle *, buffers *))T[10])(&ctx, &td)); buffer u = {0, B_EMPTY, 0}; buffers ud = {0, 1, &u}; assert(!isc(0, host, 0, &ud) && u.cb); all(u.pv, u.cb); ((uint32_t (*)(void *))T[16])(u.pv);
    r = hear(o, 1, &got, 0); handle gone = ctx; leave(); assert(((uint32_t (*)(handle *))T[9])(&gone) == SEC_E_INVALID_HANDLE && !g_items); printf("passed, closed %08x, tls %x\n", r, info[0]); return 0; }
