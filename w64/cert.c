/* crypt32's certificate stores, chains and the SSL chain policy, on the Mac's Security framework.
   Unity's engine checks every HTTPS server through these (its unitytls verifies a chain with CertGetCertificateChain
   and CertVerifyCertificateChainPolicy, and can load the ROOT store into its own TLS library): with them failing,
   no certificate was ever trusted and HTTPS from the game and from its scripts failed. The trust decision is the
   Mac's own (its anchors, its revocation and its rules for server certificates); the structures handed back have the
   Windows x64 layout, field by field. */
#include "w64.h"
#include <TargetConditionals.h>
#include <Security/Security.h>
#include <CommonCrypto/CommonDigest.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <string.h>
#include <strings.h>
int w64_wide(const uint16_t *, char *, int);
static void err(uint32_t e) { *(uint32_t *)(w64_teb() + 0x68) = e; }
#define CRYPT_E_NOT_FOUND 0x80092004u
#define CRYPT_E_EXISTS 0x80092005u
#define CRYPT_E_ASN1_BADTAG 0x8009310bu
#define E_INVALIDARG 0x80070057u
#define CERT_E_EXPIRED 0x800b0101u
#define CERT_E_UNTRUSTEDROOT 0x800b0109u
#define CERT_E_CHAINING 0x800b010au
#define CERT_E_CN_NO_MATCH 0x800b010fu
#define TRUST_E_CERT_SIGNATURE 0x80096004u

/* CERT_CONTEXT is the first member, so the pointer the program holds is the context itself */
typedef struct { uint32_t enc; uint8_t *pb; uint32_t cb; void *info; void *store; } wctx;
typedef struct { uint32_t cb; const uint8_t *pb; } blob;   /* CRYPT_DATA_BLOB */
typedef struct { const char *oid; int critical; blob v; } wext;
typedef struct {
    uint32_t ver; blob serial; const char *alg; blob algp, issuer; uint64_t from, to; blob subject; const char *key; blob keyp;
    struct { blob b; uint32_t unused; } pub, iid, sid; uint32_t next; wext *ext;
} winfo;
_Static_assert(offsetof(winfo, alg) == 24 && offsetof(winfo, from) == 64 && offsetof(winfo, key) == 96 && offsetof(winfo, pub) == 120 && offsetof(winfo, next) == 192 && sizeof(winfo) == 208 && sizeof(wext) == 32, "CERT_INFO layout");
typedef struct store store;
typedef struct { wctx w; int refs; SecCertificateRef sec; winfo info; void *mem; store *own; } cctx;   /* own: a store that lives as long as this */
struct store { uint32_t magic; int refs; cctx **v; int n, cap; pthread_mutex_t m; };
#define STORE_MAGIC 0x52545343u
static pthread_mutex_t g_refm = PTHREAD_MUTEX_INITIALIZER;

/* DER: one value at a time, never past the end */
typedef struct { const uint8_t *p, *e; } der;
static int tlv(der *d, int *tag, der *in, blob *whole) {
    const uint8_t *s = d->p; if (d->e - s < 2) return 0; size_t n = s[1], h = 2;
    if (n & 0x80) { size_t k = n & 0x7f; if (!k || k > 4 || (size_t)(d->e - s) < 2 + k) return 0; n = 0; for (size_t i = 0; i < k; i++) n = n << 8 | s[2 + i]; h += k; }
    if (n > (size_t)(d->e - s) - h) return 0;
    *tag = s[0]; if (in) *in = (der){s + h, s + h + n}; if (whole) *whole = (blob){(uint32_t)(h + n), s}; d->p = s + h + n; return 1; }
static int want(der *d, int tag, der *in, blob *whole) { int t; der k = *d; if (!tlv(&k, &t, in, whole) || t != tag) return 0; *d = k; return 1; }
static int oid_text(der o, char *s, size_t n) {
    size_t at = 0; uint64_t v = 0; int first = 1; s[0] = 0; if (o.p == o.e) return 0;
    for (; o.p < o.e; o.p++) { if (v >> 50) return 0; v = v << 7 | (*o.p & 0x7f); if (*o.p & 0x80) continue;
        int k = first ? snprintf(s, n, "%d.%llu", v < 80 ? (int)(v / 40) : 2, (unsigned long long)(v < 80 ? v % 40 : v - 80)) : snprintf(s + at, n - at, ".%llu", (unsigned long long)v);
        if (k < 0 || at + k >= n) return 0; at += k; first = 0; v = 0; }
    return !(o.e[-1] & 0x80); }
static uint64_t der_time(der *d) {   /* UTCTime or GeneralizedTime as FILETIME */
    int t; der v; if (!tlv(d, &t, &v, 0) || (t != 0x17 && t != 0x18)) return 0; char b[20] = {0}; size_t n = v.e - v.p; if (n > 18 || n < (t == 0x17 ? 11 : 13)) return 0; memcpy(b, v.p, n);
    struct tm m = {0}; int y; if (sscanf(b, t == 0x17 ? "%2d%2d%2d%2d%2d%2d" : "%4d%2d%2d%2d%2d%2d", &y, &m.tm_mon, &m.tm_mday, &m.tm_hour, &m.tm_min, &m.tm_sec) < 5) return 0;
    if (t == 0x17) y += y < 50 ? 2000 : 1900; m.tm_year = y - 1900; m.tm_mon--; return ((uint64_t)((int64_t)timegm(&m) + 11644473600ll)) * 10000000ull; }
/* CERT_INFO, from the encoded certificate. mem: the numbers and names that are not in it as they are. What cannot be read stays empty */
enum { OID = 96 };
static void ctx_info(cctx *c) {
    winfo *o = &c->info; der all = {c->w.pb, c->w.pb + c->w.cb}, cert, t, a, k, x; int tag;
    if (!want(&all, 0x30, &cert, 0) || !want(&cert, 0x30, &t, 0)) return;
    if (want(&t, 0xa0, &a, 0) && want(&a, 0x02, &k, 0) && k.p < k.e) o->ver = k.p[0];
    if (!want(&t, 0x02, &a, 0)) return; size_t sn = a.e - a.p; int n = 0;
    { der s = t; while (tlv(&s, &tag, &x, 0)) if (tag == 0xa3) { der l; if (want(&x, 0x30, &l, 0)) while (tlv(&l, &tag, 0, 0)) n++; } }
    char *m = c->mem = calloc(1, sizeof(wext) * n + OID * (n + 2) + sn + 1); if (!m) return;
    wext *e = (wext *)m; char *names = m + sizeof(wext) * n; uint8_t *serial = (uint8_t *)names + OID * (n + 2);
    for (size_t i = 0; i < sn; i++) serial[i] = a.e[-1 - (long)i]; o->serial = (blob){(uint32_t)sn, serial};   /* Windows keeps the lowest byte first */
    if (!want(&t, 0x30, &a, 0) || !want(&a, 0x06, &k, 0) || !oid_text(k, names, OID)) return; o->alg = names; o->algp = (blob){(uint32_t)(a.e - a.p), a.p};
    if (!want(&t, 0x30, 0, &o->issuer) || !want(&t, 0x30, &a, 0)) return; o->from = der_time(&a); o->to = der_time(&a);
    if (!want(&t, 0x30, 0, &o->subject) || !want(&t, 0x30, &a, 0) || !want(&a, 0x30, &k, 0) || !want(&k, 0x06, &x, 0) || !oid_text(x, names + OID, OID)) return;
    o->key = names + OID; o->keyp = (blob){(uint32_t)(k.e - k.p), k.p}; if (want(&a, 0x03, &x, 0) && x.p < x.e) { o->pub.unused = x.p[0]; o->pub.b = (blob){(uint32_t)(x.e - x.p - 1), x.p + 1}; }
    while (tlv(&t, &tag, &x, 0)) if (tag == 0xa3 && want(&x, 0x30, &a, 0)) for (int i = 0; i < n && want(&a, 0x30, &k, 0); i++) {
        char *id = names + OID * (2 + i); der v; if (!want(&k, 0x06, &v, 0) || !oid_text(v, id, OID)) break;
        int crit = want(&k, 0x01, &v, 0) && v.p < v.e && v.p[0]; if (!want(&k, 0x04, &v, 0)) break;
        e[i] = (wext){id, crit, {(uint32_t)(v.e - v.p), v.p}}; o->next = i + 1; }
    o->ext = o->next ? e : 0; }

static cctx *ctx_new(const uint8_t *pb, uint32_t cb) {
    CFDataRef d = CFDataCreate(0, pb, cb); if (!d) return 0;
    SecCertificateRef s = SecCertificateCreateWithData(0, d); CFRelease(d); if (!s) return 0;
    cctx *c = calloc(1, sizeof *c); uint8_t *copy = malloc(cb ? cb : 1);
    if (!c || !copy) { free(c); free(copy); CFRelease(s); return 0; }
    memcpy(copy, pb, cb); c->w.enc = 1; c->w.pb = copy; c->w.cb = cb; c->w.info = &c->info; c->refs = 1; c->sec = s; ctx_info(c); return c;
}
static cctx *ctx_ref(cctx *c) { if (c) { pthread_mutex_lock(&g_refm); c->refs++; pthread_mutex_unlock(&g_refm); } return c; }
static void st_free(store *s);
static void ctx_unref(cctx *c) {
    if (!c) return; pthread_mutex_lock(&g_refm); int r = --c->refs; pthread_mutex_unlock(&g_refm);
    if (r > 0) return; if (c->own) st_free(c->own); CFRelease(c->sec); free(c->mem); free(c->w.pb); free(c);
}
static int same_der(const cctx *a, const cctx *b) { return a->w.cb == b->w.cb && !memcmp(a->w.pb, b->w.pb, a->w.cb); }
static store *st(void *h) { store *s = h; return s && s->magic == STORE_MAGIC ? s : 0; }
static void st_add(store *s, cctx *c) {   /* takes a reference */
    pthread_mutex_lock(&s->m);
    if (s->n == s->cap) { int nc = s->cap ? s->cap * 2 : 16; cctx **nv = realloc(s->v, sizeof *nv * (size_t)nc); if (!nv) { pthread_mutex_unlock(&s->m); ctx_unref(c); return; } s->v = nv; s->cap = nc; }
    c->w.store = s; s->v[s->n++] = c; pthread_mutex_unlock(&s->m);
}
/* the Mac's trusted roots, for a system store named ROOT (or AuthRoot) */
static void st_fill_roots(store *s) {
#if TARGET_OS_IOS
    (void)s; return;   /* iOS has no API that lists the system's trust anchors: the ROOT store stays empty */
#else
    CFArrayRef a = 0; if (SecTrustCopyAnchorCertificates(&a) != errSecSuccess || !a) return;
    for (CFIndex i = 0; i < CFArrayGetCount(a); i++) {
        CFDataRef d = SecCertificateCopyData((SecCertificateRef)CFArrayGetValueAtIndex(a, i)); if (!d) continue;
        cctx *c = ctx_new(CFDataGetBytePtr(d), (uint32_t)CFDataGetLength(d)); CFRelease(d); if (c) st_add(s, c);
    }
    CFRelease(a);
#endif
}
static store *st_new(const char *sysname) {
    store *s = calloc(1, sizeof *s); if (!s) return 0;
    s->magic = STORE_MAGIC; s->refs = 1; pthread_mutex_init(&s->m, 0);
    if (sysname && (!strcasecmp(sysname, "ROOT") || !strcasecmp(sysname, "AuthRoot"))) st_fill_roots(s);
    return s;   /* MY, CA, Trust, a memory or collection store: empty until the program adds to it */
}
/* CertOpenStore: the provider is a small number or a name. Memory (2), System A/W (9, 10) and the registry/collection
   ones (11, 13) are known; the parameter of a system store is its name. */
W64(crypt32, CertOpenStore, void *, const char *prov, uint32_t enc, void *hprov, uint32_t flags, const void *para) {
    uintptr_t p = (uintptr_t)prov; char name[64] = {0};
    if (p >= 0x10000) {
        if (!strcasecmp(prov, "System")) { if (para) w64_wide(para, name, sizeof name); }
        else if (strcasecmp(prov, "Memory") && strcasecmp(prov, "Collection")) { err(E_INVALIDARG); return 0; }
    } else if (p == 9) { if (para) strncpy(name, para, sizeof name - 1); }
    else if (p == 10 || p == 13) { if (para) w64_wide(para, name, sizeof name); }
    else if (p != 2 && p != 11) { err(E_INVALIDARG); return 0; }
    return st_new(name[0] ? name : 0);
}
W64(crypt32, CertOpenSystemStoreW, void *, void *hprov, const uint16_t *n) { char b[64] = {0}; if (n) w64_wide(n, b, sizeof b); return st_new(b); }
W64(crypt32, CertOpenSystemStoreA, void *, void *hprov, const char *n) { return st_new(n); }
static void st_free(store *s) {
    pthread_mutex_lock(&g_refm); int r = --s->refs; pthread_mutex_unlock(&g_refm); if (r > 0) return;
    for (int i = 0; i < s->n; i++) { s->v[i]->w.store = 0; ctx_unref(s->v[i]); }
    free(s->v); s->magic = 0; pthread_mutex_destroy(&s->m); free(s);
}
W64(crypt32, CertCloseStore, int, void *h, uint32_t flags) { store *s = st(h); if (s) st_free(s); return 1; }
static cctx *ctx_of(SecCertificateRef s) {
    CFDataRef d = SecCertificateCopyData(s); if (!d) return 0; cctx *c = ctx_new(CFDataGetBytePtr(d), (uint32_t)CFDataGetLength(d)); CFRelease(d); return c;
}
/* what a server sent (schannel.c): its certificate, whose store has all of them */
void *w64_cert_remote(CFArrayRef certs) {
    if (!CFArrayGetCount(certs)) return 0; cctx *c = ctx_of((SecCertificateRef)CFArrayGetValueAtIndex(certs, 0)); if (!c) return 0;
    if (!(c->own = st_new(0))) { ctx_unref(c); return 0; } c->w.store = c->own;
    for (CFIndex i = 0; i < CFArrayGetCount(certs); i++) { cctx *k = ctx_of((SecCertificateRef)CFArrayGetValueAtIndex(certs, i)); if (k) st_add(c->own, k); }
    return c;
}
W64(crypt32, CertCreateCertificateContext, void *, uint32_t enc, const uint8_t *pb, uint32_t cb) { cctx *c = pb ? ctx_new(pb, cb) : 0; if (!c) err(CRYPT_E_ASN1_BADTAG); return c; }
W64(crypt32, CertDuplicateCertificateContext, void *, void *c) { return ctx_ref(c); }
W64(crypt32, CertFreeCertificateContext, int, void *c) { ctx_unref(c); return 1; }
/* dispositions: 1 new (an equal one is an error), 2 use the existing one, 3/5 replace, 4 always add, 6/7 add newer */
W64(crypt32, CertAddEncodedCertificateToStore, int, void *h, uint32_t enc, const uint8_t *pb, uint32_t cb, uint32_t disp, void **out) {
    if (out) *out = 0;
    cctx *c = pb ? ctx_new(pb, cb) : 0; if (!c) { err(CRYPT_E_ASN1_BADTAG); return 0; }
    store *s = st(h);
    if (!s) { if (out) *out = c; else ctx_unref(c); return 1; }
    if (disp != 4) {
        pthread_mutex_lock(&s->m); cctx *old = 0; int k = -1;
        for (int i = 0; i < s->n && !old; i++) if (same_der(s->v[i], c)) { old = s->v[i]; k = i; }
        if (old && disp == 1) { pthread_mutex_unlock(&s->m); ctx_unref(c); err(CRYPT_E_EXISTS); return 0; }
        if (old && (disp == 3 || disp == 5)) { s->v[k] = c; c->w.store = s; pthread_mutex_unlock(&s->m); old->w.store = 0; ctx_unref(old); if (out) *out = ctx_ref(c); return 1; }
        if (old) { pthread_mutex_unlock(&s->m); ctx_unref(c); if (out) *out = ctx_ref(old); return 1; }
        pthread_mutex_unlock(&s->m);
    }
    st_add(s, c); if (out) *out = ctx_ref(c); return 1;
}
W64(crypt32, CertAddCertificateContextToStore, int, void *h, wctx *c, uint32_t disp, void **out) {
    if (!c) { err(E_INVALIDARG); return 0; } return w_crypt32_CertAddEncodedCertificateToStore(h, 1, c->pb, c->cb, disp, out);
}
/* the store's entry after prev (prev is freed, as Windows does), referenced for the caller */
static cctx *st_next(store *s, cctx *prev, int (*match)(cctx *, const void *), const void *arg) {
    pthread_mutex_lock(&s->m); int i = 0;
    if (prev) { while (i < s->n && s->v[i] != prev) i++; i++; }
    cctx *r = 0; for (; i < s->n && !r; i++) if (!match || match(s->v[i], arg)) r = ctx_ref(s->v[i]);
    pthread_mutex_unlock(&s->m); if (prev) ctx_unref(prev); return r;
}
W64(crypt32, CertEnumCertificatesInStore, void *, void *h, void *prev) {
    store *s = st(h); if (!s) { err(E_INVALIDARG); return 0; }
    cctx *r = st_next(s, prev, 0, 0); if (!r) err(CRYPT_E_NOT_FOUND); return r;
}
static void sha1(const cctx *c, uint8_t o[20]) { CC_SHA1(c->w.pb, c->w.cb, o); }
static int m_sha1(cctx *c, const void *a) { const blob *b = a; uint8_t h[20]; sha1(c, h); return b && b->cb == 20 && !memcmp(b->pb, h, 20); }
static int m_same(cctx *c, const void *a) { return a && same_der(c, a); }
static int m_subj(cctx *c, const void *a) {   /* the subject's display name contains the text, case ignored */
    CFStringRef n = SecCertificateCopySubjectSummary(c->sec); char b[512] = {0};
    if (n) { CFStringGetCString(n, b, sizeof b, kCFStringEncodingUTF8); CFRelease(n); }
    return a && strcasestr(b, a) != 0;
}
/* find types: any (0), SHA-1 hash (1 << 16), an existing context (13 << 16), subject text A/W (7 << 16 | 4 / 8 << 16 | 7);
   another type finds nothing, by its error code */
W64(crypt32, CertFindCertificateInStore, void *, void *h, uint32_t enc, uint32_t fl, uint32_t type, const void *para, void *prev) {
    store *s = st(h); if (!s) { err(E_INVALIDARG); return 0; }
    char sub[512]; cctx *r = 0;
    switch (type) {
    case 0: r = st_next(s, prev, 0, 0); break;
    case 1 << 16: r = st_next(s, prev, m_sha1, para); break;
    case 13 << 16: r = st_next(s, prev, m_same, para); break;
    case 7 << 16 | 4: r = st_next(s, prev, m_subj, para); break;
    case 8 << 16 | 7: if (para && w64_wide(para, sub, sizeof sub)) r = st_next(s, prev, m_subj, sub); else if (prev) ctx_unref(prev); break;
    default: if (prev) ctx_unref(prev);
    }
    if (!r) err(CRYPT_E_NOT_FOUND); return r;
}
/* properties: SHA-1 (3), MD5 (4) and SHA-256 (107) of the encoded certificate */
W64(crypt32, CertGetCertificateContextProperty, int, cctx *c, uint32_t id, uint8_t *pv, uint32_t *pcb) {
    if (!c || !pcb) { err(E_INVALIDARG); return 0; }
    uint8_t h[32]; uint32_t n;
    if (id == 3) { n = 20; CC_SHA1(c->w.pb, c->w.cb, h); }
    else if (id == 4) { n = 16;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        CC_MD5(c->w.pb, c->w.cb, h);   /* the property Windows defines; an identifier, not a security decision */
#pragma clang diagnostic pop
    }
    else if (id == 107) { n = 32; CC_SHA256(c->w.pb, c->w.cb, h); }
    else { err(CRYPT_E_NOT_FOUND); return 0; }
    if (!pv) { *pcb = n; return 1; }
    if (*pcb < n) { *pcb = n; err(234); return 0; }   /* ERROR_MORE_DATA */
    memcpy(pv, h, n); *pcb = n; return 1;
}

/* ---- chains: CERT_CHAIN_CONTEXT, CERT_SIMPLE_CHAIN, CERT_CHAIN_ELEMENT in their Windows x64 layout */
typedef struct { uint32_t err, info; } trust;
typedef struct { uint32_t cb; void *ctx; trust t; void *rev, *iss, *app; const uint16_t *ext; } welem;
typedef struct { uint32_t cb; trust t; uint32_t n; welem **e; void *tl; int fresh; uint32_t freshtime; } wsimple;
typedef struct { uint32_t cb; trust t; uint32_t n; wsimple **c; uint32_t nlow; void **low; int fresh; uint32_t freshtime, flags; uint8_t id[16]; } wchain;
_Static_assert(offsetof(wctx, pb) == 8 && offsetof(wctx, store) == 32 && sizeof(wctx) == 40, "CERT_CONTEXT layout");
_Static_assert(offsetof(welem, ctx) == 8 && offsetof(welem, t) == 16 && offsetof(welem, ext) == 48 && sizeof(welem) == 56, "CERT_CHAIN_ELEMENT layout");
_Static_assert(offsetof(wsimple, n) == 12 && offsetof(wsimple, e) == 16 && sizeof(wsimple) == 40, "CERT_SIMPLE_CHAIN layout");
_Static_assert(offsetof(wchain, n) == 12 && offsetof(wchain, c) == 16 && offsetof(wchain, flags) == 48 && sizeof(wchain) == 72, "CERT_CHAIN_CONTEXT layout");
typedef struct {
    wchain w; wsimple s; wsimple *sp[1]; welem *ep[32]; welem e[32]; cctx *ec[32];
    CFArrayRef certs;   /* what the program presented: the leaf, then its additional store */
    CFArrayRef only;    /* the roots of the program's own chain engine: no other counts */
    CFDateRef when; int64_t oserr; int refs;
} chain;
_Static_assert(offsetof(chain, w) == 0, "the chain context is the first member");

/* CERT_TRUST_* error bits and the policy error for one evaluation's error code */
static uint32_t trust_bits(int64_t e) {
    if (!e) return 0;
    if (e == errSecCertificateExpired || e == errSecCertificateNotValidYet) return 0x1;      /* NOT_TIME_VALID */
    if (e == errSecCertificateRevoked) return 0x4;                                           /* IS_REVOKED */
    if (e == errSecInvalidSignature) return 0x8;                                             /* NOT_SIGNATURE_VALID */
    if (e == errSecCreateChainFailed) return 0x10000;            /* PARTIAL_CHAIN */
    return 0x20;                                                                             /* UNTRUSTED_ROOT */
}
static uint32_t policy_err(int64_t e) {
    if (!e) return 0;
    if (e == errSecHostNameMismatch) return CERT_E_CN_NO_MATCH;
    if (e == errSecCertificateExpired || e == errSecCertificateNotValidYet) return CERT_E_EXPIRED;
    if (e == errSecInvalidSignature) return TRUST_E_CERT_SIGNATURE;
    if (e == errSecCreateChainFailed) return CERT_E_CHAINING;
    return CERT_E_UNTRUSTEDROOT;
}
/* one evaluation of the presented certificates; anchors_too: the presented chain's own top is trusted as well */
static int64_t evaluate(CFArrayRef certs, SecPolicyRef pol, CFDateRef when, int anchors_too, CFArrayRef only, CFArrayRef *chain_out) {
    SecTrustRef t = 0; if (SecTrustCreateWithCertificates(certs, pol, &t) != errSecSuccess || !t) return errSecInternalComponent;
    if (when) SecTrustSetVerifyDate(t, when);
    if (only && (SecTrustSetAnchorCertificates(t, only) || SecTrustSetAnchorCertificatesOnly(t, true))) { CFRelease(t); return errSecNotTrusted; }
    if (anchors_too) {
        CFIndex n = CFArrayGetCount(certs);
        CFArrayRef top = CFArrayCreate(0, (const void **)&(const void *){CFArrayGetValueAtIndex(certs, n - 1)}, 1, &kCFTypeArrayCallBacks);
        SecTrustSetAnchorCertificates(t, top); SecTrustSetAnchorCertificatesOnly(t, false); CFRelease(top);
    }
    CFErrorRef e = 0; int64_t r = SecTrustEvaluateWithError(t, &e) ? 0 : (e ? CFErrorGetCode(e) : errSecNotTrusted);
    if (e) CFRelease(e);
    if (chain_out) *chain_out = SecTrustCopyCertificateChain(t);
    CFRelease(t); return r;
}
static CFDateRef filetime_date(const uint64_t *ft) {   /* 100 ns since 1601 -> seconds since 2001 */
    if (!ft || !*ft) return 0; return CFDateCreate(0, (double)*ft / 1e7 - 11644473600.0 - 978307200.0);
}
/* CERT_CHAIN_ENGINE_CONFIG: a program that brings its own roots names a store of them (hExclusiveRoot, or the older hRestrictedRoot) */
typedef struct { uint32_t magic; CFMutableArrayRef only; } engine;
W64(crypt32, CertCreateCertificateChainEngine, int, const uint8_t *cfg, engine **out) {
    if (!cfg || !out) { err(E_INVALIDARG); return 0; } uint32_t cb; void *h = 0; memcpy(&cb, cfg, 4); if (cb >= 72) memcpy(&h, cfg + 64, 8); if (!h && cb >= 16) memcpy(&h, cfg + 8, 8);
    store *s = st(h); if (h && !s) { err(E_INVALIDARG); return 0; }
    engine *e = calloc(1, sizeof *e); if (!e) { err(14); return 0; } e->magic = 0x474e4543;
    if (s) { e->only = CFArrayCreateMutable(0, 0, &kCFTypeArrayCallBacks); pthread_mutex_lock(&s->m); for (int i = 0; i < s->n; i++) CFArrayAppendValue(e->only, s->v[i]->sec); pthread_mutex_unlock(&s->m); }
    *out = e; return 1;
}
W64(crypt32, CertFreeCertificateChainEngine, void, engine *e) { if ((uintptr_t)e < 0x10000 || e->magic != 0x474e4543) return; if (e->only) CFRelease(e->only); e->magic = 0; free(e); }
W64(crypt32, CertGetCertificateChain, int, engine *eng, cctx *leaf, const uint64_t *when, void *add, const void *para, uint32_t fl, void *res, chain **out) {
    if (!leaf || !out) { err(E_INVALIDARG); return 0; }
    *out = 0; chain *c = calloc(1, sizeof *c); if (!c) { err(14); return 0; }
    CFMutableArrayRef a = CFArrayCreateMutable(0, 0, &kCFTypeArrayCallBacks); CFArrayAppendValue(a, leaf->sec);
    store *s = st(add);
    if (s) { pthread_mutex_lock(&s->m); for (int i = 0; i < s->n; i++) if (!same_der(s->v[i], leaf)) CFArrayAppendValue(a, s->v[i]->sec); pthread_mutex_unlock(&s->m); }
    c->certs = a; c->when = filetime_date(when);
    SecPolicyRef pol = SecPolicyCreateBasicX509(); CFArrayRef built = 0;
    if ((uintptr_t)eng >= 0x10000) { if (eng->magic != 0x474e4543) { CFRelease(pol); CFRelease(a); free(c); err(6); return 0; } if (eng->only) c->only = CFRetain(eng->only); }   /* 0 and 1: the user's and the computer's */
    c->oserr = evaluate(a, pol, c->when, 0, c->only, &built); CFRelease(pol);
    uint32_t bits = trust_bits(c->oserr);
    /* the elements: the chain the Mac built (leaf first); the presented leaf when it built none */
    CFIndex n = built ? CFArrayGetCount(built) : 0; if (n > 32) n = 32;
    for (CFIndex i = 0; i < (n ? n : 1); i++) {
        cctx *ec = 0;
        if (n) { CFDataRef d = SecCertificateCopyData((SecCertificateRef)CFArrayGetValueAtIndex(built, i)); if (d) { ec = ctx_new(CFDataGetBytePtr(d), (uint32_t)CFDataGetLength(d)); CFRelease(d); } }
        if (!ec) ec = ctx_ref(leaf);
        c->ec[i] = ec; c->e[i].cb = sizeof(welem); c->e[i].ctx = ec; c->e[i].t.err = i == 0 ? bits & 0x1 : 0;
        c->ep[i] = &c->e[i]; c->s.n = (uint32_t)i + 1;
    }
    if (built) CFRelease(built);
    if (bits & 0x20 && c->s.n) c->e[c->s.n - 1].t.err |= 0x20;
    c->s.cb = sizeof(wsimple); c->s.t.err = bits; c->s.e = c->ep; c->sp[0] = &c->s;
    c->w.cb = sizeof(wchain); c->w.t.err = bits; c->w.n = 1; c->w.c = c->sp; c->w.flags = fl;
    c->refs = 1; *out = c; return 1;
}
W64(crypt32, CertFreeCertificateChain, void, chain *c) {
    if (!c) return;
    pthread_mutex_lock(&g_refm); int r = --c->refs; pthread_mutex_unlock(&g_refm); if (r > 0) return;
    for (uint32_t i = 0; i < c->s.n; i++) ctx_unref(c->ec[i]);
    if (c->certs) CFRelease(c->certs); if (c->when) CFRelease(c->when); if (c->only) CFRelease(c->only); free(c);
}
W64(crypt32, CertDuplicateCertificateChain, void *, chain *c) { if (c) { pthread_mutex_lock(&g_refm); c->refs++; pthread_mutex_unlock(&g_refm); } return c; }
/* CERT_CHAIN_POLICY_PARA { cbSize, dwFlags, pvExtraPolicyPara }; SSL_EXTRA_CERT_CHAIN_POLICY_PARA { cbSize, dwAuthType
   (1 client, 2 server), fdwChecks, pwszServerName }; CERT_CHAIN_POLICY_STATUS { cbSize, dwError, lChainIndex,
   lElementIndex, pvExtraPolicyStatus } */
typedef struct { uint32_t cb, flags; const void *extra; } wppara;
typedef struct { uint32_t cb, auth, checks; const uint16_t *server; } wssl;
typedef struct { uint32_t cb, error; int32_t chain, elem; void *extra; } wpstatus;
_Static_assert(offsetof(wppara, extra) == 8 && offsetof(wssl, server) == 16 && offsetof(wpstatus, extra) == 16, "policy structures");
/* policies: BASE (1) and BASIC_CONSTRAINTS (5) answer from the chain; SSL (4) evaluates again with the server name */
W64(crypt32, CertVerifyCertificateChainPolicy, int, const char *oid, chain *c, const wppara *para, wpstatus *status) {
    if (!c || !status) { err(E_INVALIDARG); return 0; }
    uintptr_t o = (uintptr_t)oid; uint32_t pflags = para ? para->flags : 0, e;
    status->chain = status->elem = -1;
    if (o == 4) {
        const wssl *x = para ? para->extra : 0; char host[512] = {0};
        if (x && x->server) w64_wide(x->server, host, sizeof host);
        uint32_t checks = x ? x->checks : 0;
        int no_name = (checks & 0x1000) || (pflags & 0x40) || !host[0];               /* IGNORE_CERT_CN_INVALID */
        int any_ca = (checks & 0x100) || (pflags & 0x10);                             /* IGNORE_UNKNOWN_CA, ALLOW_UNKNOWN_CA */
        int any_date = (checks & 0x2000) || (pflags & 0x7);                           /* IGNORE_CERT_DATE_INVALID, NOT_TIME_VALID */
        int server = !x || x->auth != 1;
        int64_t r = 0;
        /* an unknown root the caller accepts: evaluated again with the presented chain's own top trusted, so the server
           name and the dates are still checked */
        for (int anchors_too = 0; anchors_too < 2; anchors_too++) {
            CFStringRef h = no_name ? 0 : CFStringCreateWithCString(0, host, kCFStringEncodingUTF8);
            SecPolicyRef pol = SecPolicyCreateSSL(server, h); if (h) CFRelease(h);
            r = evaluate(c->certs, pol, c->when, anchors_too, c->only, 0); CFRelease(pol);
            if (!(policy_err(r) == CERT_E_UNTRUSTEDROOT && any_ca) || c->only) break;
        }
        e = policy_err(r);
        if (e == CERT_E_EXPIRED && any_date) e = 0;
    } else if (o == 1 || o == 5 || o == 2) {
        e = policy_err(c->oserr);
        if (e == CERT_E_UNTRUSTEDROOT && (pflags & 0x10)) e = 0;
        if (e == CERT_E_EXPIRED && (pflags & 0x7)) e = 0;
    } else { err(E_INVALIDARG); return 0; }
    status->error = e; if (e) status->chain = status->elem = 0;
    return 1;
}

/* ---- names. A name with a zero byte in it is left out: cut off there it would look like another one */
static CFStringRef der_text(int tag, der v) {
    CFStringEncoding e = tag == 0x0c ? kCFStringEncodingUTF8 : tag == 0x1e ? kCFStringEncodingUTF16BE : tag == 0x13 || tag == 0x14 || tag == 0x16 || tag == 0x82 || tag == 0x81 || tag == 0x86 ? kCFStringEncodingISOLatin1 : 0;
    if (!e && tag != 0x0c) return 0; CFStringRef s = CFStringCreateWithBytes(0, v.p, v.e - v.p, e, false); if (!s) return 0;
    for (CFIndex i = 0; i < CFStringGetLength(s); i++) if (!CFStringGetCharacterAtIndex(s, i)) { CFRelease(s); return 0; } return s; }
static CFStringRef name_part(blob n, const char *oid) {   /* the last one: the most specific */
    der d = {n.pb, n.pb + n.cb}, l, set, a, v; int t; char id[OID]; CFStringRef r = 0; if (!want(&d, 0x30, &l, 0)) return 0;
    while (want(&l, 0x31, &set, 0)) while (want(&set, 0x30, &a, 0)) if (want(&a, 0x06, &v, 0) && oid_text(v, id, OID) && !strcmp(id, oid) && tlv(&a, &t, &v, 0)) { CFStringRef s = der_text(t, v); if (s) { if (r) CFRelease(r); r = s; } }
    return r; }
static const wext *ext_of(const winfo *i, const char *oid) { for (uint32_t k = 0; k < i->next; k++) if (!strcmp(i->ext[k].oid, oid)) return &i->ext[k]; return 0; }
static void alt_names(const winfo *i, int tag, CFMutableArrayRef to) {
    const wext *x = ext_of(i, "2.5.29.17"); if (!x) return; der d = {x->v.pb, x->v.pb + x->v.cb}, l, v; int t; if (!want(&d, 0x30, &l, 0)) return;
    while (tlv(&l, &t, &v, 0)) if (t == tag) { CFStringRef s = der_text(t, v); if (s) { if (CFStringGetLength(s)) CFArrayAppendValue(to, s); CFRelease(s); } } }
/* the names that CertGetNameString answers with. all: every DNS name */
static CFMutableArrayRef names_of(const cctx *c, uint32_t type, uint32_t fl, const char *oid) {
    CFMutableArrayRef a = CFArrayCreateMutable(0, 0, &kCFTypeArrayCallBacks); blob n = fl & 1 ? c->info.issuer : c->info.subject; CFStringRef s = 0;
    if (type == 6) { if (!(fl & 1)) alt_names(&c->info, 0x82, a); if (CFArrayGetCount(a) || (!(fl & 1) && ext_of(&c->info, "2.5.29.17"))) return a; s = name_part(n, "2.5.4.3"); }
    else if (type == 1) { if (!(fl & 1)) alt_names(&c->info, 0x81, a); if (!CFArrayGetCount(a)) s = name_part(n, "1.2.840.113549.1.9.1"); }
    else if (type == 7) { if (!(fl & 1)) alt_names(&c->info, 0x86, a); }
    else if (type == 3) { if (oid) s = name_part(n, oid); }
    else if (type == 4 || type == 5) { static const char *const o[] = {"2.5.4.3", "2.5.4.11", "2.5.4.10", "1.2.840.113549.1.9.1"}; for (int i = 0; i < 4 && !s; i++) s = name_part(n, o[i]); }
    if (s) { CFArrayAppendValue(a, s); CFRelease(s); } return a; }
static uint32_t name_string(const cctx *c, uint32_t type, uint32_t fl, const char *oid, void *o, uint32_t cch, int wide) {
    CFMutableArrayRef a = c ? names_of(c, type, fl, oid) : CFArrayCreateMutable(0, 0, &kCFTypeArrayCallBacks); int all = type == 6 && (fl & 2); uint32_t at = 0; CFIndex n = CFArrayGetCount(a); if (!all && n > 1) n = 1;
    #define PUT(ch) do { if (o && at < cch) { if (wide) ((uint16_t *)o)[at] = (ch); else ((char *)o)[at] = (ch) < 256 ? (char)(ch) : '?'; } at++; } while (0)
    for (CFIndex i = 0; i < n; i++) { CFStringRef s = CFArrayGetValueAtIndex(a, i); for (CFIndex k = 0; k < CFStringGetLength(s); k++) PUT(CFStringGetCharacterAtIndex(s, k)); if (all) PUT(0); }
    PUT(0); CFRelease(a); if (!o || !cch) return at;
    if (at > cch) { at = cch; for (uint32_t k = 1; k <= (all ? 2u : 1u) && k <= cch; k++) if (wide) ((uint16_t *)o)[cch - k] = 0; else ((char *)o)[cch - k] = 0; } return at; }
W64(crypt32, CertGetNameStringW, uint32_t, const cctx *c, uint32_t type, uint32_t fl, const char *oid, uint16_t *o, uint32_t cch) { return name_string(c, type, fl, oid, o, cch, 1); }
W64(crypt32, CertGetNameStringA, uint32_t, const cctx *c, uint32_t type, uint32_t fl, const char *oid, char *o, uint32_t cch) { return name_string(c, type, fl, oid, o, cch, 0); }
W64(crypt32, CertFindExtension, const wext *, const char *oid, uint32_t n, const wext *e) { for (uint32_t i = 0; oid && e && i < n; i++) if (e[i].oid && !strcmp(e[i].oid, oid)) return &e[i]; return 0; }

/* CryptDecodeObjectEx: the alternative names of a certificate (X509_ALTERNATE_NAME). Others fail by their error code */
typedef struct { uint32_t choice; union { uint16_t *s; blob b; }; } walt;
_Static_assert(sizeof(walt) == 24 && offsetof(walt, b) == 8, "CERT_ALT_NAME_ENTRY layout");
void *w64_native_fn(const char *, const char *);
W64(crypt32, CryptDecodeObjectEx, int, uint32_t enc, const char *type, const uint8_t *pb, uint32_t cb, uint32_t fl, void *para, void *out, uint32_t *pcb) {
    if (!pcb || !pb) { err(E_INVALIDARG); return 0; }
    if ((uintptr_t)type < 0x10000 ? (uintptr_t)type != 12 : strcmp(type, "2.5.29.17") && strcmp(type, "2.5.29.7")) { err(2); return 0; }
    der d = {pb, pb + cb}, l, k, v; int t, n = 0; size_t size = 16; if (!want(&d, 0x30, &l, 0)) { err(CRYPT_E_ASN1_BADTAG); return 0; }
    #define USED(t) ((t) == 0x81 || (t) == 0x82 || (t) == 0x86 || (t) == 0x87 || (t) == 0xa4)
    for (k = l; tlv(&k, &t, &v, 0); ) if (USED(t)) { n++; size += sizeof(walt) + ((v.e - v.p) * 2 + 2 + 7 & ~7ul); } if (k.p != k.e) { err(CRYPT_E_ASN1_BADTAG); return 0; }
    uint8_t *o = out;
    if (fl & 0x8000) { if (!out) { err(E_INVALIDARG); return 0; } o = ((WINAPI64 void *(*)(uint32_t, uint64_t))w64_native_fn("KERNEL32.dll", "LocalAlloc"))(0, size); *(void **)out = o; if (!o) { err(14); return 0; } }
    else if (!out) { *pcb = (uint32_t)size; return 1; } else if (*pcb < size) { *pcb = (uint32_t)size; err(234); return 0; }
    *pcb = (uint32_t)size; memset(o, 0, size); walt *w = (walt *)(o + 16); uint8_t *text = (uint8_t *)(w + n); int i = 0;
    for (k = l; tlv(&k, &t, &v, 0); ) if (USED(t)) { size_t m = v.e - v.p; w[i].choice = (t & 0x1f) + 1;
        if (t == 0x87 || t == 0xa4) { memcpy(text, v.p, m); w[i].b = (blob){(uint32_t)m, text}; }
        else { if (memchr(v.p, 0, m)) m = 0; for (size_t j = 0; j < m; j++) ((uint16_t *)text)[j] = v.p[j]; w[i].s = (uint16_t *)text; }
        text += (v.e - v.p) * 2 + 2 + 7 & ~7ul; i++; }
    *(uint32_t *)o = n; *(void **)(o + 8) = w; return 1;
}
/* base64, with or without the lines around it. The length, or -1 */
static long base64(const char *s, size_t n, int header, uint8_t *o) {
    if (header) { const char *a = memmem(s, n, "-----BEGIN ", 11), *b = a ? memmem(a + 11, n - (a + 11 - s), "-----", 5) : 0; if (!b) return -1; b += 5; const char *e = memmem(b, n - (b - s), "-----END ", 9); if (!e) return -1; s = b; n = e - b; }
    uint32_t v = 0; int k = 0, pad = 0; long at = 0;
    for (size_t i = 0; i < n; i++) { int c = (uint8_t)s[i], x = c >= 'A' && c <= 'Z' ? c - 'A' : c >= 'a' && c <= 'z' ? c - 'a' + 26 : c >= '0' && c <= '9' ? c - '0' + 52 : c == '+' ? 62 : c == '/' ? 63 : -1;
        if (c == ' ' || c == '\n' || c == '\r' || c == '\t') continue; if (c == '=') { pad++; continue; } if (x < 0 || pad) return -1;
        v = v << 6 | (uint32_t)x; if (++k == 4) { if (o) { o[at] = v >> 16; o[at + 1] = v >> 8; o[at + 2] = v; } at += 3; k = 0; v = 0; } }
    if (k == 1 || pad > 2 || (pad && (k + pad) != 4)) return -1; if (k == 2) { if (o) o[at] = v >> 4; at++; } if (k == 3) { if (o) { o[at] = v >> 10; o[at + 1] = v >> 2; } at += 2; } return at; }
W64(crypt32, CryptStringToBinaryA, int, const char *s, uint32_t n, uint32_t fl, uint8_t *o, uint32_t *pcb, uint32_t *skip, uint32_t *flags) {
    if (!s || !pcb) { err(E_INVALIDARG); return 0; } if (!n) n = (uint32_t)strlen(s); uint32_t how = fl & 0xfffffff; long k = -1; int got = 0;
    if (how == 0 || how == 6 || how == 7) k = base64(s, n, 1, 0); if (k < 0 && (how == 1 || how == 6 || how == 7)) { k = base64(s, n, 0, 0); got = 1; }
    if (k < 0 && (how == 2 || how == 7)) { k = n; got = 2; } if (k < 0) { err(13); return 0; }
    uint32_t room = *pcb; *pcb = (uint32_t)k; if (skip) *skip = 0; if (flags) *flags = got; if (!o) return 1; if (room < k) { err(234); return 0; }
    if (got == 2) memcpy(o, s, n); else base64(s, n, !got, o); return 1;
}
/* CryptQueryObject: one certificate, encoded or as text, from memory. A signed file or another kind is not found */
W64(crypt32, CryptQueryObject, int, uint32_t from, const blob *b, uint32_t want_what, uint32_t formats, uint32_t fl, uint32_t *enc, uint32_t *what, uint32_t *format, void **hstore, void **hmsg, void **ctx) {
    if (hstore) *hstore = 0; if (hmsg) *hmsg = 0; if (ctx) *ctx = 0;
    if (from != 2 || !b || !b->pb || !(want_what & 2)) { err(CRYPT_E_NOT_FOUND); return 0; }
    cctx *c = formats & 2 ? ctx_new(b->pb, b->cb) : 0; int f = 1; uint8_t *raw = c ? 0 : malloc(b->cb + 3);
    if (raw) { long n = formats & 4 ? base64((const char *)b->pb, b->cb, 1, raw) : -1; if (n < 0 && (formats & 4)) n = base64((const char *)b->pb, b->cb, 0, raw); if (n > 0) c = ctx_new(raw, (uint32_t)n); f = 2; free(raw); }
    if (!c) { err(CRYPT_E_NOT_FOUND); return 0; }
    if (enc) *enc = 1; if (what) *what = 1; if (format) *format = f; if (hstore) { store *s = st_new(0); if (s) st_add(s, ctx_ref(c)); *hstore = s; }
    if (ctx) *ctx = c; else ctx_unref(c); return 1;
}
