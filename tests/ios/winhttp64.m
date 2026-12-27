/* w64/winhttp.m against the small server of test_winhttp64.py: each function is asked for as a game asks for it. */
#include "../../w64/loader.c"
#include <assert.h>
#include <pthread.h>
#include <unistd.h>
#undef NDEBUG
static __thread uint32_t teb[1024];
#define LAST teb[0x68 / 4]
uint8_t w64_missing_tab[16]; int w64_plugin_mode, w64_offline; void w64_seh_thread(void) {} void w64_k32_thread_end(void) {}
void *a64_cb(void *f) { return f; }   /* the callbacks here are our own code */
#define F(name, ret, ...) ((ret (*)(__VA_ARGS__))need(name))
static void *need(const char *name) { void *f = find_native("WINHTTP.dll", name); if (!f) { fprintf(stderr, "no %s\n", name); abort(); } return f; }
#define OPEN F("WinHttpOpen", void *, const uint16_t *, uint32_t, void *, void *, uint32_t)
#define CONNECT F("WinHttpConnect", void *, void *, const uint16_t *, uint16_t, uint32_t)
#define REQ F("WinHttpOpenRequest", void *, void *, const uint16_t *, const uint16_t *, void *, void *, const uint16_t **, uint32_t)
#define HEAD F("WinHttpAddRequestHeaders", int, void *, const uint16_t *, uint32_t, uint32_t)
#define SEND F("WinHttpSendRequest", int, void *, const uint16_t *, uint32_t, const void *, uint32_t, uint32_t, uint64_t)
#define RECV F("WinHttpReceiveResponse", int, void *, void *)
#define AVAIL F("WinHttpQueryDataAvailable", int, void *, uint32_t *)
#define READB F("WinHttpReadData", int, void *, void *, uint32_t, uint32_t *)
#define WRITEB F("WinHttpWriteData", int, void *, const void *, uint32_t, uint32_t *)
#define QUERY F("WinHttpQueryHeaders", int, void *, uint32_t, const uint16_t *, void *, uint32_t *, uint32_t *)
#define CLOSE F("WinHttpCloseHandle", int, void *)
#define SETOPT F("WinHttpSetOption", int, void *, uint32_t, const void *, uint32_t)
#define GETOPT F("WinHttpQueryOption", int, void *, uint32_t, void *, uint32_t *)
#define CALLBACK F("WinHttpSetStatusCallback", uint64_t, void *, void *, uint32_t, uint64_t)
static uint16_t port; static char body[1 << 16];
static int is(const uint16_t *w, const char *s) { while (*s && *w == (uint8_t)*s) w++, s++; return !*s && !*w; }
static uint32_t code(void *r) { uint32_t v = 0, n = 4; assert(QUERY(r, 19 | 0x20000000, 0, &v, &n, 0)); return v; }
static uint32_t all(void *r) { uint32_t t = 0, k; do { assert(READB(r, body + t, sizeof body - 1 - t, &k)); t += k; } while (k); body[t] = 0; return t; }
static void *ask(void *c, const uint16_t *verb, const uint16_t *path) { return REQ(c, verb, path, 0, 0, 0, 0); }
static uint32_t get(void *c, const uint16_t *path) { void *r = ask(c, 0, path); assert(r && SEND(r, 0, 0, 0, 0, 0, 0) && RECV(r, 0)); uint32_t s = code(r); all(r); assert(CLOSE(r)); return s; }

static void waits_for_answer(void) {
    void *s = OPEN(u"Probe/1.0", 0, 0, 0, 0), *c = CONNECT(s, u"127.0.0.1", port, 0), *r; uint16_t w[600]; uint32_t n, k;
    const uint16_t *types[] = {u"text/html", u"*/*", 0}; r = REQ(c, u"POST", u"/echo?a=1%20b&c=\u00e9", 0, 0, types, 0);
    assert(HEAD(r, u"X-One: 1\r\nX-Two: 2\r\n", ~0u, 0x20000000) && HEAD(r, u"X-One: 3", ~0u, 0xa0000000) && HEAD(r, u"X-Two: 4", ~0u, 0x40000000));
    LAST = 0; assert(!HEAD(r, u"X-One: 5", ~0u, 0x10000000) && LAST == 12155); LAST = 0; assert(!HEAD(r, u"X-No: 5", ~0u, 0x80000000) && LAST == 12150);
    LAST = 0; assert(!RECV((void *)0x1234, 0) && LAST == 6); LAST = 0; assert(!RECV(c, 0) && LAST == 12018); LAST = 0; assert(!AVAIL(r, &k) && LAST == 12019);
    assert(SEND(r, u"X-Three: 5", ~0u, "hello", 5, 5, 0) && RECV(r, 0) && code(r) == 200); assert(AVAIL(r, &k) && k); all(r);
    assert(strstr(body, "POST /echo?a=1%20b&c=%C3%A9\n") && strstr(body, "\nx-one: 3\n") && strstr(body, "\nx-two: 2, 4\n") && strstr(body, "\nx-three: 5\n") && strstr(body, "\nuser-agent: Probe/1.0\n"));
    assert(strstr(body, "\naccept: text/html, */*\n") && strstr(body, "\naccept-encoding: identity\n") && strstr(body, "\n\nhello") && !strstr(body, "urlencoded"));
    n = sizeof w; assert(QUERY(r, 1, 0, w, &n, 0) && is(w, "text/plain") && n == 20); n = 4; LAST = 0; assert(!QUERY(r, 1, 0, w, &n, 0) && LAST == 122 && n == 22);
    LAST = 0; n = sizeof w; assert(!QUERY(r, 0xffff, u"X-Nothing", w, &n, 0) && LAST == 12150); uint32_t ix = 0; n = sizeof w; assert(QUERY(r, 0xffff, u"x-answer", w, &n, &ix) && is(w, "yes") && ix == 1); n = sizeof w; assert(!QUERY(r, 0xffff, u"x-answer", w, &n, &ix) && LAST == 12150);
    n = sizeof w; assert(QUERY(r, 22, 0, w, &n, 0) && !memcmp(w, u"HTTP/1.1 200 OK\r\n", 34) && w[n / 2 - 1] == '\n' && w[n / 2 - 3] == '\n'); uint16_t st[8]; n = 16; assert(QUERY(r, 11 | 0x40000000, 0, st, &n, 0) && st[0] == 1994 && st[1] == 11 && st[2] == 0 && st[3] == 6 && st[4] == 8 && st[6] == 37);
    n = sizeof w; assert(QUERY(r, 0x80000000u | 0xffff, u"X-One", w, &n, 0) && is(w, "3")); assert(CLOSE(r)); LAST = 0; assert(!CLOSE(r) && LAST == 6);

    r = ask(c, u"PUT", u"/echo"); assert(SEND(r, 0, 0, "ab", 2, 6, 0) && WRITEB(r, "cd", 2, &k) && k == 2 && WRITEB(r, "ef", 2, &k) && RECV(r, 0)); all(r); assert(strstr(body, "\n\nabcdef") && strstr(body, "\ncontent-length: 6\n")); CLOSE(r);
    r = ask(c, u"POST", u"/echo"); assert(HEAD(r, u"Transfer-Encoding: chunked", ~0u, 0x20000000) && SEND(r, 0, 0, 0, 0, 0, 0) && WRITEB(r, "3\r\nabc\r\n", 8, &k) && WRITEB(r, "a\r\n0123456789\r\n0\r\n\r\n", 20, &k) && RECV(r, 0)); all(r); assert(strstr(body, "\n\nabc0123456789") && !strstr(body, "0123456789\r")); CLOSE(r);

    r = ask(c, 0, u"/redirect"); assert(SEND(r, 0, 0, 0, 0, 0, 0) && RECV(r, 0) && code(r) == 200); n = sizeof w; assert(GETOPT(r, 34, w, &n) && w[n / 2 - 1] == 'o'); all(r); assert(strstr(body, "GET /echo\n")); CLOSE(r);
    r = ask(c, 0, u"/redirect"); uint32_t v = 0; assert(SETOPT(r, 88, &v, 4) && SEND(r, 0, 0, 0, 0, 0, 0) && RECV(r, 0) && code(r) == 302); n = sizeof w; assert(QUERY(r, 33, 0, w, &n, 0) && is(w, "/echo")); CLOSE(r);
    r = ask(c, 0, u"/packed"); assert(HEAD(r, u"Accept-Encoding: gzip", ~0u, 0x20000000) && SEND(r, 0, 0, 0, 0, 0, 0) && RECV(r, 0)); n = sizeof w; assert(!QUERY(r, 29, 0, w, &n, 0) && !QUERY(r, 5, 0, w, &n, 0)); assert(all(r) == 5000 && body[4999] == 'z'); CLOSE(r);

    assert(get(c, u"/cookie") == 200 && get(c, u"/echo") == 200 && strstr(body, "\ncookie: id=7\n")); { void *s2 = OPEN(0, 0, 0, 0, 0), *c2 = CONNECT(s2, u"127.0.0.1", port, 0); assert(get(c2, u"/echo") == 200 && !strstr(body, "cookie")); CLOSE(c2); CLOSE(s2); }
    r = ask(c, 0, u"/private"); uint32_t a = 0, b = 0; assert(SEND(r, 0, 0, 0, 0, 0, 0) && RECV(r, 0) && code(r) == 401 && F("WinHttpQueryAuthSchemes", int, void *, uint32_t *, uint32_t *, uint32_t *)(r, &a, &b, &v) && a == 1 && b == 1 && !v);
    assert(F("WinHttpSetCredentials", int, void *, uint32_t, uint32_t, const uint16_t *, const uint16_t *, void *)(r, 0, 1, u"me", u"secret", 0) && SEND(r, 0, 0, 0, 0, 0, 0) && RECV(r, 0) && code(r) == 200); all(r); assert(strstr(body, "welcome")); CLOSE(r);

    /* more than is held in memory at once: it waits for the program and arrives whole */
    r = ask(c, 0, u"/big"); assert(SEND(r, 0, 0, 0, 0, 0, 0) && RECV(r, 0)); usleep(300000); uint64_t sum = 0, len = 0; do { assert(READB(r, body, sizeof body, &k)); for (uint32_t i = 0; i < k; i++) sum += (uint8_t)body[i]; len += k; } while (k); assert(len == 40 << 20 && sum == (uint64_t)(40 << 20) / 256 * (255 * 128)); CLOSE(r);
    r = ask(c, 0, u"/cut"); assert(SEND(r, 0, 0, 0, 0, 0, 0) && RECV(r, 0)); int ok; while ((ok = READB(r, body, sizeof body, &k)) && k); assert(!ok && LAST == 12030); CLOSE(r);
    F("WinHttpSetTimeouts", int, void *, int, int, int, int)(s, 500, 500, 500, 500); { void *c3 = CONNECT(s, u"127.0.0.1", port, 0); r = ask(c3, 0, u"/slow"); LAST = 0; assert(!SEND(r, 0, 0, 0, 0, 0, 0) && LAST == 12002); CLOSE(r); CLOSE(c3); }
    { void *c3 = CONNECT(s, u"127.0.0.1", 1, 0); r = ask(c3, 0, u"/"); LAST = 0; assert(!SEND(r, 0, 0, 0, 0, 0, 0) && LAST == 12029); CLOSE(r); CLOSE(c3); }
    w64_offline = 1; r = ask(c, 0, u"/echo"); LAST = 0; assert(!SEND(r, 0, 0, 0, 0, 0, 0) && LAST == 12007); CLOSE(r); w64_offline = 0;
    r = ask(c, 0, u"/echo"); CLOSE(s); CLOSE(c); assert(SEND(r, 0, 0, 0, 0, 0, 0) && RECV(r, 0) && code(r) == 200); CLOSE(r);   /* closed in the other order */
}

/* the same with callbacks: a small state machine, as C++ REST libraries have it */
static pthread_mutex_t gm = PTHREAD_MUTEX_INITIALIZER; static pthread_cond_t gc = PTHREAD_COND_INITIALIZER; static int closed; static char way[256]; static uint32_t failures; static struct { char d[4096]; uint32_t n; } got; static pthread_t by;
static void step(void *h, uint64_t ctx, uint32_t st, void *info, uint32_t n) {
    static char part[100]; size_t w = strlen(way); if (st != 0x400) { if (by) assert(pthread_equal(by, pthread_self()) || st == 0x10 || st == 0x4000); }
#define SAY(x) (way[w] = x, way[w + 1] = 0)
    switch (st) {
        case 0x400000: assert(ctx == 77 && !by); by = pthread_self(); SAY('s'); assert(RECV(h, 0)); break;
        case 0x20000: SAY('h'); assert(code(h) == 200 && AVAIL(h, 0)); break;
        case 0x40000: assert(n == 4); if (!*(uint32_t *)info) { SAY('e'); assert(CLOSE(h)); } else assert(READB(h, part, sizeof part, 0)); break;
        case 0x80000: assert(info == part && n <= sizeof part); memcpy(got.d + got.n, part, n); got.n += n; assert(AVAIL(h, 0)); break;
        case 0x200000: failures = ((uint32_t *)info)[2]; assert(n == 16); SAY('f'); CLOSE(h); break;
        case 0x800: assert(*(void **)info == h); SAY('c'); pthread_mutex_lock(&gm); closed = 1; pthread_cond_signal(&gc); pthread_mutex_unlock(&gm); break; } }
static void begin(void) { by = 0; way[0] = 0; closed = 0; failures = 0; got.n = 0; }
static void end(void) { pthread_mutex_lock(&gm); while (!closed) pthread_cond_wait(&gc, &gm); pthread_mutex_unlock(&gm); }
static void calling(void) {
    void *s = OPEN(u"Probe/2.0", 0, 0, 0, 0x10000000), *c = CONNECT(s, u"127.0.0.1", port, 0), *r;
    begin(); r = ask(c, 0, u"/echo?later"); assert(!CALLBACK(r, step, ~0u, 0)); assert(SEND(r, 0, 0, 0, 0, 0, 77)); end(); got.d[got.n] = 0; assert(!strcmp(way, "shec") && strstr(got.d, "GET /echo?later\n") && strstr(got.d, "probe: end"));
    begin(); { void *c1 = CONNECT(s, u"127.0.0.1", 1, 0); r = ask(c1, 0, u"/"); CALLBACK(r, step, ~0u, 0); assert(SEND(r, 0, 0, 0, 0, 0, 77)); end(); assert(!strcmp(way, "fc") && failures == 12029); CLOSE(c1); }
    begin(); r = ask(c, 0, u"/slow"); CALLBACK(r, step, ~0u, 0); assert(SEND(r, 0, 0, 0, 0, 0, 77)); usleep(200000); assert(CLOSE(r)); end(); assert(!strcmp(way, "fc") && failures == 12017);   /* closed while it waits */
    begin(); r = ask(c, 0, u"/echo"); CALLBACK(r, step, ~0u, 0); assert(CLOSE(r)); end(); assert(!strcmp(way, "c")); CLOSE(c); CLOSE(s);
}
typedef struct { uint32_t size; uint16_t *scheme; uint32_t nscheme; int kind; uint16_t *host; uint32_t nhost; uint16_t port; uint16_t *user; uint32_t nuser; uint16_t *pass; uint32_t npass; uint16_t *path; uint32_t npath; uint16_t *extra; uint32_t nextra; } parts;
static void addresses(void) {
    int (*crack)(const uint16_t *, uint32_t, uint32_t, parts *) = need("WinHttpCrackUrl"), (*create)(const parts *, uint32_t, uint16_t *, uint32_t *) = need("WinHttpCreateUrl"); assert(sizeof(parts) == 104);
    const uint16_t *u = u"https://bob:pw@a.example:8443/x/y?q=1#f"; parts p = {104}; p.nscheme = p.nhost = p.nuser = p.npass = p.npath = p.nextra = ~0u; assert(crack(u, 0, 0, &p) && p.kind == 2 && p.port == 8443 && p.nscheme == 5 && p.host == u + 15 && p.nhost == 9 && p.nuser == 3 && p.npass == 2 && p.npath == 4 && p.nextra == 6);
    uint16_t host[32], path[64]; parts q = {104, .host = host, .nhost = 32, .path = path, .npath = 64}; assert(crack(u"http://b.example/a%20b?c", 0, 0x10000000, &q) && q.port == 80 && is(host, "b.example") && is(path, "/a b?c") && q.npath == 6);
    q.nhost = 5; LAST = 0; assert(!crack(u"http://b.example/", 0, 0, &q) && LAST == 122 && q.nhost == 10); assert(!crack(u"ftp://b.example/", 0, 0, &q) && LAST == 12006); assert(!crack(u"http://b:99999/", 0, 0, &q) && LAST == 12005);
    uint16_t o[80]; uint32_t n = 5; assert(!create(&p, 0, o, &n) && LAST == 122 && n == 40); n = 80; assert(create(&p, 0, o, &n) && n == 39 && !memcmp(o, u, 80));
}
int main(int n, char **v) { port = (uint16_t)atoi(v[1]); pthread_key_create(&g_key, 0); pthread_setspecific(g_key, teb); alarm(60); addresses(); waits_for_answer(); calling(); puts("passed"); return 0; }
