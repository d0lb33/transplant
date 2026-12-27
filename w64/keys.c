/* bcrypt's keys on the Security framework: ECDSA on the P-256, P-384 and P-521 curves, RSA, and AES (CBC, ECB).
   A game signs its sign-in requests with a key it makes, and checks signatures of files with one it carries. The keys
   go in and out in Windows' own layouts. Hashing is in pro.c, which hands on what is not a hash. */
#include "w64.h"
#ifndef DAISY_W32
#include <Security/Security.h>
#include <CommonCrypto/CommonCrypto.h>
#include <stdlib.h>
#include <string.h>
int w64_wide(const uint16_t *, char *, int);
enum { NO_MEMORY = 0xc0000017u, BAD_HANDLE = 0xc0000008u, BAD_PARAM = 0xc000000du, SMALL = 0xc0000023u, UNSUPPORTED = 0xc00000bbu, BAD_SIGNATURE = 0xc000a000u, BAD_SIZE = 0xc0000206u, BAD_DATA = 0xc000003eu, FAILED_ = 0xc0000001u };
enum { EC = 1, RSA, AES };
typedef struct { int tag, kind, bits, ecb; char name[16]; SecKeyRef pub, priv; uint8_t raw[32]; } key;   /* tag: 2 an algorithm, 3 a key (pro.c: 1 a hash) */
static key *is(void *h, int tag) { key *k = h; return k && k->tag == tag ? k : 0; }
/* the algorithm by its name, or none */
void *w64_key_alg(const char *n) {
    static const struct { const char *n; int kind, bits; } t[] = {{"ECDSA_P256", EC, 256}, {"ECDSA_P384", EC, 384}, {"ECDSA_P521", EC, 521}, {"RSA", RSA, 0}, {"RSA_SIGN", RSA, 0}, {"AES", AES, 0}};
    for (int i = 0; i < 6; i++) if (!strcmp(n, t[i].n)) { key *k = calloc(1, sizeof *k); if (!k) return 0; k->tag = 2; k->kind = t[i].kind; k->bits = t[i].bits; strcpy(k->name, n); return k; }
    return 0; }
static uint32_t size(const key *k) { return (uint32_t)(k->bits + 7) / 8; }
static CFMutableDictionaryRef about(const key *k, CFStringRef class) {
    CFMutableDictionaryRef d = CFDictionaryCreateMutable(0, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks); int b = k->bits; CFNumberRef n = CFNumberCreate(0, kCFNumberIntType, &b);
    CFDictionarySetValue(d, kSecAttrKeyType, k->kind == EC ? kSecAttrKeyTypeECSECPrimeRandom : kSecAttrKeyTypeRSA); CFDictionarySetValue(d, kSecAttrKeySizeInBits, n); if (class) CFDictionarySetValue(d, kSecAttrKeyClass, class); CFRelease(n); return d; }
static SecKeyRef from(const key *k, CFDataRef raw, CFStringRef class) { CFMutableDictionaryRef d = about(k, class); CFErrorRef e = 0; SecKeyRef r = SecKeyCreateWithData(raw, d, &e); if (e) CFRelease(e); CFRelease(d); return r; }
static uint32_t prop_text(const char *s, void *o, uint32_t n, uint32_t *r) { uint32_t k = (uint32_t)strlen(s) + 1; if (r) *r = k * 2; if (!o) return 0; if (n < k * 2) return SMALL; for (uint32_t i = 0; i < k; i++) ((uint16_t *)o)[i] = (uint8_t)s[i]; return 0; }
uint32_t w64_key_get(void *h, const char *p, void *o, uint32_t n, uint32_t *r) {
    key *k = h; uint32_t v;
    if (!strcmp(p, "AlgorithmName")) return prop_text(k->name, o, n, r); if (!strcmp(p, "ChainingMode")) return k->kind == AES ? prop_text(k->ecb ? "ChainingModeECB" : "ChainingModeCBC", o, n, r) : UNSUPPORTED;
    if (!strcmp(p, "ObjectLength") && k->kind == AES) v = 512; else if (!strcmp(p, "BlockLength")) v = k->kind == AES ? 16 : size(k); else if (!strcmp(p, "KeyLength") || !strcmp(p, "KeyStrength")) v = (uint32_t)k->bits; else if (!strcmp(p, "SignatureLength") && k->kind != AES) v = k->kind == EC ? size(k) * 2 : size(k);
    else return UNSUPPORTED;
    if (r) *r = 4; if (!o) return 0; if (n < 4) return SMALL; memcpy(o, &v, 4); return 0; }
uint32_t w64_key_set(void *h, const char *p, const void *v) {
    key *k = h; char m[32]; if (k->kind != AES || strcmp(p, "ChainingMode")) return UNSUPPORTED; if (!v || !w64_wide(v, m, 32)) return BAD_PARAM;
    if (!strcmp(m, "ChainingModeCBC")) k->ecb = 0; else if (!strcmp(m, "ChainingModeECB")) k->ecb = 1; else return UNSUPPORTED; return 0; }

/* ---- DER, as much as an RSA key and an ECDSA signature need */
static size_t der_len(uint8_t *o, size_t n) { if (n < 128) { if (o) *o = (uint8_t)n; return 1; } int k = n < 256 ? 1 : 2; if (o) { *o++ = (uint8_t)(0x80 | k); if (k == 2) *o++ = (uint8_t)(n >> 8); *o = (uint8_t)n; } return (size_t)k + 1; }
static size_t der_int(uint8_t *o, const uint8_t *p, size_t n) { while (n > 1 && !*p) p++, n--; size_t z = *p >> 7, h = 1 + der_len(0, n + z); if (o) { o[0] = 2; der_len(o + 1, n + z); if (z) o[h] = 0; memcpy(o + h + z, p, n); } return h + z + n; }
static CFDataRef der_ints(int c, const uint8_t *const *p, const size_t *n) {
    size_t t = 0; for (int i = 0; i < c; i++) t += der_int(0, p[i], n[i]); CFMutableDataRef d = CFDataCreateMutable(0, 0); CFDataSetLength(d, (CFIndex)(1 + der_len(0, t) + t));
    uint8_t *o = CFDataGetMutableBytePtr(d); *o++ = 0x30; o += der_len(o, t); for (int i = 0; i < c; i++) o += der_int(o, p[i], n[i]); return d; }
static const uint8_t *der_next(const uint8_t *p, const uint8_t *e, int tag, size_t *n) {   /* what is inside; null for anything else */
    if (e - p < 2 || *p++ != tag) return 0; size_t k = *p++; if (k & 0x80) { int c = k & 0x7f; if (c < 1 || c > 2 || e - p < c) return 0; for (k = 0; c--;) k = k << 8 | *p++; } if ((size_t)(e - p) < k) return 0; *n = k; return p; }
static int der_put(const uint8_t *p, size_t n, uint8_t *o, size_t w) { while (n > w && !*p) p++, n--; if (n > w) return 0; memset(o, 0, w - n); memcpy(o + w - n, p, n); return 1; }

/* ---- keys in and out */
enum { ECS1 = 0x31534345, RSA1 = 0x31415352, RSA2, RSA3 };
W64(bcrypt, BCryptDestroyKey, uint32_t, void *h) { key *k = is(h, 3); if (!k) return BAD_HANDLE; if (k->pub) CFRelease(k->pub); if (k->priv) CFRelease(k->priv); memset_s(k, sizeof *k, 0, sizeof *k); free(k); return 0; }
static key *new_key(const key *a) { key *k = malloc(sizeof *k); if (k) { *k = *a; k->tag = 3; k->pub = k->priv = 0; } return k; }
W64(bcrypt, BCryptGenerateKeyPair, uint32_t, void *a, void **o, uint32_t bits, uint32_t fl) {
    key *g = is(a, 2); if (!g) return BAD_HANDLE; if (!o) return BAD_PARAM; *o = 0; if (g->kind == AES) return UNSUPPORTED;
    if (g->kind == EC ? bits && (int)bits != g->bits : bits < 1024 || bits > 4096 || bits % 64) return BAD_PARAM; key *k = new_key(g); if (!k) return NO_MEMORY; if (g->kind == RSA) k->bits = (int)bits; *o = k; return 0; }
W64(bcrypt, BCryptFinalizeKeyPair, uint32_t, void *h, uint32_t fl) {
    key *k = is(h, 3); if (!k || k->kind == AES) return BAD_HANDLE; if (k->pub) return BAD_HANDLE; CFMutableDictionaryRef d = about(k, 0); CFErrorRef e = 0; k->priv = SecKeyCreateRandomKey(d, &e); CFRelease(d); if (e) CFRelease(e);
    if (k->priv) k->pub = SecKeyCopyPublicKey(k->priv); return k->pub ? 0 : FAILED_; }
W64(bcrypt, BCryptImportKeyPair, uint32_t, void *a, void *z, const uint16_t *type, void **o, const uint8_t *b, uint32_t n, uint32_t fl) {
    key *g = is(a, 2); char t[32]; if (!g) return BAD_HANDLE; if (!o || !b || n < 8 || !type || !w64_wide(type, t, 32)) return BAD_PARAM; *o = 0; uint32_t w[6] = {0}; memcpy(w, b, n < 24 ? 8 : 24); key *k; CFDataRef raw; int own;
    if (g->kind == EC) {
        own = !strcmp(t, "ECCPRIVATEBLOB"); uint32_t c = size(g), curve = g->bits == 256 ? 0 : g->bits == 384 ? 2 : 4; if (!own && strcmp(t, "ECCPUBLICBLOB")) return UNSUPPORTED; if (w[0] != ECS1 + ((curve + (uint32_t)own) << 24) || w[1] != c || n < 8 + c * (own ? 3 : 2)) return BAD_PARAM;
        CFMutableDataRef d = CFDataCreateMutable(0, 0); CFDataAppendBytes(d, (const uint8_t[]){4}, 1); CFDataAppendBytes(d, b + 8, (CFIndex)c * (own ? 3 : 2)); raw = d; k = new_key(g);
    } else if (g->kind == RSA) {
        int full = !strcmp(t, "RSAFULLPRIVATEBLOB"); own = full; if (!full && strcmp(t, "RSAPUBLICBLOB")) return UNSUPPORTED;   /* without d the system cannot make a private key */
        uint64_t need = 24ull + w[2] + w[3] + (full ? (uint64_t)w[4] * 3 + (uint64_t)w[5] * 2 + w[3] : 0); if (n < 24 || w[0] != (full ? RSA3 : RSA1) || !w[2] || !w[3] || w[3] > 2048 || w[2] > w[3] || w[4] > w[3] || w[5] > w[3] || (full && (!w[4] || !w[5])) || n < need || w[1] > w[3] * 8) return BAD_PARAM;
        const uint8_t *e = b + 24, *m = e + w[2], *p = m + w[3], *q = p + w[4], *dp = q + w[5], *dq = dp + w[4], *iq = dq + w[5], *dd = iq + w[4], zero = 0;
        raw = full ? der_ints(9, (const uint8_t *[]){&zero, m, e, dd, p, q, dp, dq, iq}, (size_t[]){1, w[3], w[2], w[3], w[4], w[5], w[4], w[5], w[4]}) : der_ints(2, (const uint8_t *[]){m, e}, (size_t[]){w[3], w[2]}); k = new_key(g); if (k) k->bits = (int)w[1];
    } else return UNSUPPORTED;
    if (!k) { CFRelease(raw); return NO_MEMORY; }
    SecKeyRef s = from(k, raw, own ? kSecAttrKeyClassPrivate : kSecAttrKeyClassPublic); CFRelease(raw); if (own) { k->priv = s; k->pub = s ? SecKeyCopyPublicKey(s) : 0; } else k->pub = s;
    if (!k->pub) { w_bcrypt_BCryptDestroyKey(k); return BAD_PARAM; } *o = k; return 0; }
W64(bcrypt, BCryptExportKey, uint32_t, void *h, void *z, const uint16_t *type, uint8_t *o, uint32_t n, uint32_t *r, uint32_t fl) {
    key *k = is(h, 3); char t[32]; if (!k) return BAD_HANDLE; if (!r || !type || !w64_wide(type, t, 32)) return BAD_PARAM; *r = 0; if (k->kind == AES || !k->pub) return UNSUPPORTED;
    int full = k->kind == RSA && !strcmp(t, "RSAFULLPRIVATEBLOB"), own = full || (k->kind == RSA ? !strcmp(t, "RSAPRIVATEBLOB") : !strcmp(t, "ECCPRIVATEBLOB")); if (!own && strcmp(t, k->kind == RSA ? "RSAPUBLICBLOB" : "ECCPUBLICBLOB")) return UNSUPPORTED; if (own && !k->priv) return BAD_PARAM;
    CFDataRef d = SecKeyCopyExternalRepresentation(own ? k->priv : k->pub, 0); if (!d) return FAILED_; const uint8_t *p = CFDataGetBytePtr(d), *e = p + CFDataGetLength(d); uint32_t c = size(k), st = 0;
    if (k->kind == EC) { uint32_t w[2] = {ECS1 + (((k->bits == 256 ? 0u : k->bits == 384 ? 2u : 4u) + (uint32_t)own) << 24), c}, need = 8 + c * (own ? 3 : 2); *r = need; if (e - p != 1 + (long)c * (own ? 3 : 2)) st = FAILED_; else if (o && n < need) st = SMALL; else if (o) { memcpy(o, w, 8); memcpy(o + 8, p + 1, need - 8); } }
    else {
        size_t l; const uint8_t *v[9]; size_t s[9]; int c9 = own ? 9 : 2; p = der_next(p, e, 0x30, &l); for (int i = 0; p && i < c9; i++) { p = der_next(p, e, 2, &l); if (p) { while (l > 1 && !*p) p++, l--; v[i] = p; s[i] = l; p += l; } }
        int m = own, x = own ? 2 : 1; if (!p) st = FAILED_; else { uint32_t half = (c + 1) / 2, w[6] = {own ? full ? RSA3 : RSA2 : RSA1, (uint32_t)k->bits, (uint32_t)s[x], c, own ? half : 0, own ? half : 0}, need = 24 + w[2] + c + (own ? half * 2 : 0) + (full ? half * 3 + c : 0); *r = need;
            if (o && n < need) st = SMALL; else if (o) { memcpy(o, w, 24); o += 24; memcpy(o, v[x], s[x]); o += s[x]; int good = der_put(v[m], s[m], o, c); o += c; for (int i = 4; own && i < (full ? 9 : 6); i++, o += half) good &= der_put(v[i], s[i], o, half); if (full) good &= der_put(v[3], s[3], o, c); if (!good) st = FAILED_; } } }
    CFRelease(d); return st; }

/* ---- signatures. ECDSA's is r and s side by side in Windows, DER in the system. */
static uint32_t way(const key *k, const void *pad, uint32_t n, uint32_t fl, SecKeyAlgorithm *a) {
    int i = n == 20 ? 0 : n == 32 ? 1 : n == 48 ? 2 : n == 64 ? 3 : -1;
    if (k->kind == EC) { const SecKeyAlgorithm t[] = {kSecKeyAlgorithmECDSASignatureDigestX962SHA1, kSecKeyAlgorithmECDSASignatureDigestX962SHA256, kSecKeyAlgorithmECDSASignatureDigestX962SHA384, kSecKeyAlgorithmECDSASignatureDigestX962SHA512}; if (i < 0) return BAD_PARAM; *a = t[i]; return 0; }
    if (k->kind != RSA) return UNSUPPORTED; if (!(fl & 10)) return BAD_PARAM; if (!pad) return BAD_PARAM; const uint16_t *name = *(const uint16_t *const *)pad; char m[16] = "";
    if (name) { w64_wide(name, m, 16); const char *const h[] = {"SHA1", "SHA256", "SHA384", "SHA512"}; if (i < 0 || strcmp(m, h[i])) return BAD_PARAM; }
    if (fl & 2) { const SecKeyAlgorithm t[] = {kSecKeyAlgorithmRSASignatureDigestPKCS1v15SHA1, kSecKeyAlgorithmRSASignatureDigestPKCS1v15SHA256, kSecKeyAlgorithmRSASignatureDigestPKCS1v15SHA384, kSecKeyAlgorithmRSASignatureDigestPKCS1v15SHA512}; *a = name ? t[i] : kSecKeyAlgorithmRSASignatureDigestPKCS1v15Raw; return 0; }
    const SecKeyAlgorithm t[] = {kSecKeyAlgorithmRSASignatureDigestPSSSHA1, kSecKeyAlgorithmRSASignatureDigestPSSSHA256, kSecKeyAlgorithmRSASignatureDigestPSSSHA384, kSecKeyAlgorithmRSASignatureDigestPSSSHA512}; if (!name) return BAD_PARAM; if (((const uint32_t *)pad)[2] != n) return UNSUPPORTED; *a = t[i]; return 0; }   /* the system's salt is as long as the hash */
W64(bcrypt, BCryptSignHash, uint32_t, void *h, const void *pad, const uint8_t *p, uint32_t n, uint8_t *o, uint32_t on, uint32_t *r, uint32_t fl) {
    key *k = is(h, 3); if (!k) return BAD_HANDLE; if (!p || !r) return BAD_PARAM; SecKeyAlgorithm a; uint32_t e = way(k, pad, n, fl, &a), c = size(k), need = k->kind == EC ? c * 2 : c; if (e) return e; if (!k->priv) return BAD_PARAM; *r = need; if (!o) return 0; if (on < need) return SMALL;
    CFDataRef d = CFDataCreate(0, p, n); CFErrorRef why = 0; CFDataRef s = SecKeyCreateSignature(k->priv, a, d, &why); CFRelease(d); if (why) CFRelease(why); if (!s) return FAILED_; const uint8_t *q = CFDataGetBytePtr(s), *end = q + CFDataGetLength(s); size_t l;
    if (k->kind == EC) { int good = (q = der_next(q, end, 0x30, &l)) && (q = der_next(q, end, 2, &l)) && der_put(q, l, o, c) && (q = der_next(q + l, end, 2, &l)) && der_put(q, l, o + c, c); e = good ? 0 : FAILED_; } else if (end - q == need) memcpy(o, q, need); else e = FAILED_;
    CFRelease(s); return e; }
W64(bcrypt, BCryptVerifySignature, uint32_t, void *h, const void *pad, const uint8_t *p, uint32_t n, const uint8_t *s, uint32_t sn, uint32_t fl) {
    key *k = is(h, 3); if (!k) return BAD_HANDLE; if (!p || !s) return BAD_PARAM; SecKeyAlgorithm a; uint32_t e = way(k, pad, n, fl, &a), c = size(k); if (e) return e; if (!k->pub) return BAD_PARAM; if (sn != (k->kind == EC ? c * 2 : c)) return BAD_SIGNATURE;
    CFDataRef d = CFDataCreate(0, p, n), g = k->kind == EC ? der_ints(2, (const uint8_t *[]){s, s + c}, (size_t[]){c, c}) : CFDataCreate(0, s, sn); CFErrorRef why = 0; int ok = SecKeyVerifySignature(k->pub, a, d, g, &why); if (why) CFRelease(why); CFRelease(d); CFRelease(g); return ok ? 0 : BAD_SIGNATURE; }

/* ---- AES, and RSA's own encryption */
W64(bcrypt, BCryptGenerateSymmetricKey, uint32_t, void *a, void **o, void *z, uint32_t zn, const uint8_t *s, uint32_t n, uint32_t fl) { key *g = is(a, 2); if (!g) return BAD_HANDLE; if (g->kind != AES) return UNSUPPORTED; if (!o || !s || (n != 16 && n != 24 && n != 32)) return BAD_PARAM; key *k = new_key(g); if (!k) return NO_MEMORY; k->bits = (int)n * 8; memcpy(k->raw, s, n); *o = k; return 0; }
static uint32_t rsa(key *k, int out, const uint8_t *p, uint32_t n, const void *pad, uint8_t *o, uint32_t on, uint32_t *r, uint32_t fl) {
    SecKeyAlgorithm a; if (fl & 2) a = kSecKeyAlgorithmRSAEncryptionPKCS1; else if (fl & 4 && pad) { char m[16]; const void *const *q = pad; if (!q[0] || !w64_wide(q[0], m, 16)) return BAD_PARAM; if (((const uint32_t *)pad)[4]) return UNSUPPORTED; a = !strcmp(m, "SHA1") ? kSecKeyAlgorithmRSAEncryptionOAEPSHA1 : !strcmp(m, "SHA256") ? kSecKeyAlgorithmRSAEncryptionOAEPSHA256 : 0; if (!a) return UNSUPPORTED; } else return UNSUPPORTED;
    SecKeyRef s = out ? k->pub : k->priv; if (!s) return BAD_PARAM; if (!o) { *r = size(k); return 0; } CFDataRef d = CFDataCreate(0, p, n); CFErrorRef why = 0; CFDataRef x = out ? SecKeyCreateEncryptedData(s, a, d, &why) : SecKeyCreateDecryptedData(s, a, d, &why); CFRelease(d); if (why) CFRelease(why); if (!x) return out ? BAD_PARAM : BAD_DATA;
    uint32_t l = (uint32_t)CFDataGetLength(x), e = 0; *r = l; if (on < l) e = SMALL; else memcpy(o, CFDataGetBytePtr(x), l); CFRelease(x); return e; }
static uint32_t crypt_(void *h, int out, const uint8_t *p, uint32_t n, const void *pad, uint8_t *iv, uint32_t ivn, uint8_t *o, uint32_t on, uint32_t *r, uint32_t fl) {
    key *k = is(h, 3); if (!k) return BAD_HANDLE; if (!r || (n && !p)) return BAD_PARAM; if (k->kind == RSA) return rsa(k, out, p, n, pad, o, on, r, fl); if (k->kind != AES) return UNSUPPORTED;
    int fill = fl & 1; if (!(out && fill) && n % 16) return BAD_SIZE; if (iv && ivn != 16) return BAD_PARAM; uint32_t need = out && fill ? (n / 16 + 1) * 16 : n; if (!o) { *r = need; return 0; } if (out && on < need) { *r = need; return SMALL; }
    uint8_t zero[16] = {0}, end[16], *t = malloc(need + 16); if (!t) return NO_MEMORY; size_t got = 0; CCCryptorStatus s = CCCrypt(out ? kCCEncrypt : kCCDecrypt, kCCAlgorithmAES, (k->ecb ? kCCOptionECBMode : 0) | (fill ? kCCOptionPKCS7Padding : 0), k->raw, (size_t)k->bits / 8, k->ecb ? 0 : iv ? iv : zero, p, n, t, need + 16, &got);
    uint32_t e = s ? BAD_DATA : got > on ? SMALL : 0; if (!s) *r = (uint32_t)got; if (!e) { if (iv && !k->ecb && need) { memcpy(end, out ? t + got - 16 : p + n - 16, 16); memcpy(iv, end, 16); } memcpy(o, t, got); }   /* the next call goes on where this one ended */
    memset_s(t, need + 16, 0, need + 16); free(t); return e; }
W64(bcrypt, BCryptEncrypt, uint32_t, void *h, const uint8_t *p, uint32_t n, const void *pad, uint8_t *iv, uint32_t ivn, uint8_t *o, uint32_t on, uint32_t *r, uint32_t fl) { return crypt_(h, 1, p, n, pad, iv, ivn, o, on, r, fl); }
W64(bcrypt, BCryptDecrypt, uint32_t, void *h, const uint8_t *p, uint32_t n, const void *pad, uint8_t *iv, uint32_t ivn, uint8_t *o, uint32_t on, uint32_t *r, uint32_t fl) { return crypt_(h, 0, p, n, pad, iv, ivn, o, on, r, fl); }
#endif
