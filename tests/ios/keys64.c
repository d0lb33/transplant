/* w64/keys.c and the hashes of w64/pro.c, as a game asks for them. The arguments are an RSA modulus and the signature of
   "abc" that OpenSSL made with its key (PKCS#1, SHA-256), and one with the salted padding. */
#include "../../w64/loader.c"
#include <assert.h>
#undef NDEBUG
static __thread uint32_t teb[1024];
uint8_t w64_missing_tab[16]; int w64_plugin_mode; void w64_seh_thread(void) {} void w64_k32_thread_end(void) {}
__thread char *a64_va; void *a64_cb(void *f) { return f; }
int w64_wide(const uint16_t *w, char *o, int n) { int i = 0; for (; w[i] && i < n - 1; i++) o[i] = (char)w[i]; o[i] = 0; return i + 1; }
#define F(name, ...) ((uint32_t (*)(__VA_ARGS__))need(name))
static void *need(const char *n) { void *f = find_native("bcrypt.dll", n); if (!f) { fprintf(stderr, "no %s\n", n); abort(); } return f; }
#define ALG F("BCryptOpenAlgorithmProvider", void **, const uint16_t *, void *, uint32_t)
#define CLOSE F("BCryptCloseAlgorithmProvider", void *, uint32_t)
#define IMPORT F("BCryptImportKeyPair", void *, void *, const uint16_t *, void **, const uint8_t *, uint32_t, uint32_t)
#define EXPORT F("BCryptExportKey", void *, void *, const uint16_t *, uint8_t *, uint32_t, uint32_t *, uint32_t)
#define SIGN F("BCryptSignHash", void *, const void *, const uint8_t *, uint32_t, uint8_t *, uint32_t, uint32_t *, uint32_t)
#define VERIFY F("BCryptVerifySignature", void *, const void *, const uint8_t *, uint32_t, const uint8_t *, uint32_t, uint32_t)
#define DESTROY F("BCryptDestroyKey", void *)
#define GET F("BCryptGetProperty", void *, const uint16_t *, void *, uint32_t, uint32_t *, uint32_t)
static uint32_t hex(const char *s, uint8_t *o) { uint32_t n = 0; for (unsigned v; sscanf(s, "%2x", &v) == 1; s += 2) o[n++] = (uint8_t)v; return n; }
static void sha256(const char *s, uint8_t *o) { void *a, *h; assert(!ALG(&a, u"SHA256", 0, 0) && !F("BCryptCreateHash", void *, void **, void *, uint32_t, void *, uint32_t, uint32_t)(a, &h, 0, 0, 0, 0, 0) && !F("BCryptHashData", void *, const void *, uint32_t, uint32_t)(h, s, (uint32_t)strlen(s), 0) && !F("BCryptFinishHash", void *, uint8_t *, uint32_t, uint32_t)(h, o, 32, 0)); F("BCryptDestroyHash", void *)(h); CLOSE(a, 0); }
static void pair(void *a, const uint16_t *priv, const uint16_t *pub, uint32_t bits, uint32_t magic, uint32_t sig, const void *pad, uint32_t fl) {
    void *k, *p, *q; uint8_t d[32], s[512], b[4000]; uint32_t n, m, v = 0; sha256("a request", d); assert(!F("BCryptGenerateKeyPair", void *, void **, uint32_t, uint32_t)(a, &k, bits, 0) && EXPORT(k, 0, pub, 0, 0, &n, 0) && !F("BCryptFinalizeKeyPair", void *, uint32_t)(k, 0));
    assert(!EXPORT(k, 0, pub, 0, 0, &n, 0) && EXPORT(k, 0, pub, b, n - 1, &m, 0) == 0xc0000023u && m == n && !EXPORT(k, 0, pub, b, sizeof b, &m, 0) && m == n && *(uint32_t *)b == magic && !IMPORT(a, 0, pub, &p, b, n, 0));
    assert(!EXPORT(k, 0, priv, b, sizeof b, &n, 0) && !IMPORT(a, 0, priv, &q, b, n, 0)); assert(!GET(k, u"SignatureLength", &v, 4, &n, 0) && v == sig && !GET(k, u"KeyLength", &v, 4, &n, 0) && v == bits);
    assert(!SIGN(q, pad, d, 32, 0, 0, &n, fl) && n == sig && SIGN(q, pad, d, 32, s, sig - 1, &n, fl) == 0xc0000023u && !SIGN(q, pad, d, 32, s, sizeof s, &n, fl) && n == sig && !VERIFY(p, pad, d, 32, s, n, fl)); assert(SIGN(p, pad, d, 32, s, sizeof s, &n, fl));
    s[9] ^= 1; assert(VERIFY(p, pad, d, 32, s, n, fl) == 0xc000a000u); s[9] ^= 1; d[0] ^= 1; assert(VERIFY(p, pad, d, 32, s, n, fl) == 0xc000a000u && VERIFY(p, pad, d, 32, s, n - 1, fl)); assert(!DESTROY(k) && !DESTROY(p) && !DESTROY(q)); }
int main(int argc, char **v) {
    pthread_key_create(&g_key, 0); pthread_setspecific(g_key, teb); void *a, *k; uint8_t b[1200], s[600], d[32]; uint32_t n, m;
    assert(ALG(&a, u"NOTHING", 0, 0) == 0xc0000225u && !a);
    /* RFC 6979, A.2.5: P-256, SHA-256, "sample" */
    assert(!ALG(&a, u"ECDSA_P256", 0, 0)); uint32_t head[2] = {0x31534345, 32}; memcpy(b, head, 8); hex("60FED4BA255A9D31C961EB74C6356D68C049B8923B61FA6CE669622E60F29FB67903FE1008B8BC99A41AE9E95628BC64F2F1B20C2D7E9F5177A3C294D4462299", b + 8);
    hex("EFD48B2AACB6A8FD1140DD9CD45E81D69D2C877B56AAF991C34D0EA84EAF3716F7CB1C942D657C41D436C7A1B6E29F65F3E900DBB9AFF4064DC4AB2F843ACDA8", s); sha256("sample", d); assert(!IMPORT(a, 0, u"ECCPUBLICBLOB", &k, b, 72, 0) && !VERIFY(k, 0, d, 32, s, 64, 0)); s[40] ^= 4; assert(VERIFY(k, 0, d, 32, s, 64, 0) == 0xc000a000u); DESTROY(k);
    b[20] ^= 1; assert(IMPORT(a, 0, u"ECCPUBLICBLOB", &k, b, 72, 0) && !k); b[20] ^= 1; b[0]++; assert(IMPORT(a, 0, u"ECCPUBLICBLOB", &k, b, 72, 0)); b[0]--; assert(IMPORT(a, 0, u"ECCPUBLICBLOB", &k, b, 71, 0)); CLOSE(a, 0);
    const struct { const uint16_t *n; uint32_t bits, magic; } ec[] = {{u"ECDSA_P256", 256, 0x31534345}, {u"ECDSA_P384", 384, 0x33534345}, {u"ECDSA_P521", 521, 0x35534345}};
    for (int i = 0; i < 3; i++) for (int j = 0; j < (i ? 4 : 40); j++) { assert(!ALG(&a, ec[i].n, 0, 0)); pair(a, u"ECCPRIVATEBLOB", u"ECCPUBLICBLOB", ec[i].bits, ec[i].magic, (ec[i].bits + 7) / 8 * 2, 0, 0); CLOSE(a, 0); }   /* often: a short r or s is one in 128 */
    /* RSA, against OpenSSL */
    assert(!ALG(&a, u"RSA", 0, 0)); const void *pkcs[1] = {u"SHA256"}; struct { const void *a; uint32_t salt; } pss = {u"SHA256", 32}, other = {u"SHA256", 20}; m = hex(v[1], b + 27); uint32_t r[6] = {0x31415352, m * 8, 3, m, 0, 0}; memcpy(b, r, 24); memcpy(b + 24, "\1\0\1", 3); sha256("abc", d);
    assert(!IMPORT(a, 0, u"RSAPUBLICBLOB", &k, b, 27 + m, 0) && hex(v[2], s) == m && !VERIFY(k, pkcs, d, 32, s, m, 2) && VERIFY(k, &pss, d, 32, s, m, 8) == 0xc000a000u); assert(hex(v[3], s) == m && !VERIFY(k, &pss, d, 32, s, m, 8) && VERIFY(k, &other, d, 32, s, m, 8) == 0xc00000bbu && VERIFY(k, pkcs, d, 32, s, m, 2) == 0xc000a000u); assert(!EXPORT(k, 0, u"RSAPUBLICBLOB", s, sizeof s, &n, 0) && n == 27 + m && !memcmp(s, b, n)); DESTROY(k);
    pair(a, u"RSAFULLPRIVATEBLOB", u"RSAPUBLICBLOB", 2048, 0x31415352, 256, pkcs, 2); pair(a, u"RSAFULLPRIVATEBLOB", u"RSAPUBLICBLOB", 2048, 0x31415352, 256, &pss, 8); for (uint32_t i = 0; i < 27 + m; i += 40) assert(IMPORT(a, 0, u"RSAPUBLICBLOB", &k, b, i, 0));
#define RSA_(f, k, p, n, o, on, r) F(f, void *, const void *, uint32_t, const void *, void *, uint32_t, void *, uint32_t, uint32_t *, uint32_t)(k, p, n, 0, 0, 0, o, on, r, 2)
    assert(!F("BCryptGenerateKeyPair", void *, void **, uint32_t, uint32_t)(a, &k, 1024, 0) && !F("BCryptFinalizeKeyPair", void *, uint32_t)(k, 0) && !RSA_("BCryptEncrypt", k, "secret", 6, s, sizeof s, &n) && n == 128 && !RSA_("BCryptDecrypt", k, s, 128, b, sizeof b, &n) && n == 6 && !memcmp(b, "secret", 6)); DESTROY(k); CLOSE(a, 0);
    /* AES: NIST SP 800-38A, F.1.1 and F.2.1 */
#define AES_(f, k, p, n, iv, o, on, r, fl) F(f, void *, const void *, uint32_t, const void *, void *, uint32_t, void *, uint32_t, uint32_t *, uint32_t)(k, p, n, 0, iv, iv ? 16 : 0, o, on, r, fl)
    uint8_t key[16], iv[16], t[64], want[64]; hex("2b7e151628aed2a6abf7158809cf4f3c", key); hex("000102030405060708090a0b0c0d0e0f", iv); hex("6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e51", t); assert(!ALG(&a, u"AES", 0, 0) && !F("BCryptGenerateSymmetricKey", void *, void **, void *, uint32_t, const void *, uint32_t, uint32_t)(a, &k, 0, 0, key, 16, 0));
    hex("7649abac8119b246cee98e9b12e9197d5086cb9b507219ee95db113a917678b2", want); assert(!AES_("BCryptEncrypt", k, t, 16, iv, s, 16, &n, 0) && n == 16 && !AES_("BCryptEncrypt", k, t + 16, 16, iv, s + 16, 16, &n, 0) && !memcmp(s, want, 32));   /* in two calls: the vector goes on */
    hex("000102030405060708090a0b0c0d0e0f", iv); assert(!AES_("BCryptDecrypt", k, s, 32, iv, s, 32, &n, 0) && n == 32 && !memcmp(s, t, 32)); assert(AES_("BCryptEncrypt", k, t, 17, iv, s, 64, &n, 0) == 0xc0000206u && !AES_("BCryptEncrypt", k, t, 17, iv, 0, 0, &n, 1) && n == 32);
    hex("000102030405060708090a0b0c0d0e0f", iv); assert(!AES_("BCryptEncrypt", k, t, 17, iv, s, 64, &n, 1) && n == 32); hex("000102030405060708090a0b0c0d0e0f", iv); assert(!AES_("BCryptDecrypt", k, s, 32, iv, b, 64, &n, 1) && n == 17 && !memcmp(b, t, 17));
    assert(!F("BCryptSetProperty", void *, const uint16_t *, const void *, uint32_t, uint32_t)(k, u"ChainingMode", u"ChainingModeECB", 32, 0) && !AES_("BCryptEncrypt", k, t, 16, 0, s, 16, &n, 0)); hex("3ad77bb40d7a3660a89ecaf32466ef97", want); assert(!memcmp(s, want, 16)); assert(F("BCryptSetProperty", void *, const uint16_t *, const void *, uint32_t, uint32_t)(k, u"ChainingMode", u"ChainingModeGCM", 32, 0) == 0xc00000bbu); assert(!DESTROY(k)); CLOSE(a, 0);
    puts("passed"); return 0; }
