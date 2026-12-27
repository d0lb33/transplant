/* w64/cred.m as a game asks for it. "keep" in one process, then "again" in another: what was kept is still there. */
#include "../../w64/loader.c"
#include <assert.h>
#undef NDEBUG
static __thread uint32_t teb[1024];
uint8_t w64_missing_tab[16]; int w64_plugin_mode; void w64_seh_thread(void) {} void w64_k32_thread_end(void) {}
__thread char *a64_va; void *a64_cb(void *f) { return f; }
int w64_wide(const uint16_t *w, char *o, int n) { int i = 0; for (; w[i] && i < n - 1; i++) o[i] = (char)w[i]; o[i] = 0; return i + 1; }
static void *need(const char *n) { void *f = find_native("ADVAPI32.dll", n); if (!f) { fprintf(stderr, "no %s\n", n); abort(); } return f; }
#define F(n, ...) ((int (*)(__VA_ARGS__))need(n))
#define LAST teb[0x68 / 4]
typedef struct { uint16_t *word; uint32_t flags, size; uint8_t *value; } attr;
typedef struct { uint32_t flags, type; uint16_t *target, *comment; uint64_t written; uint32_t size; uint8_t *blob; uint32_t persist, attrs; attr *attr; uint16_t *alias, *user; } cred;
#define WRITE F("CredWriteW", const cred *, uint32_t)
#define READ F("CredReadW", const uint16_t *, uint32_t, uint32_t, cred **)
#define DELETE F("CredDeleteW", const uint16_t *, uint32_t, uint32_t)
#define LIST F("CredEnumerateW", const uint16_t *, uint32_t, uint32_t *, cred ***)
#define FREE F("CredFree", void *)
static int same(const uint16_t *a, const uint16_t *b) { while (*a && *a == *b) a++, b++; return *a == *b; }
static void there(void) {
    cred *c = 0, **l; uint32_t n;
    assert(READ(u"game|USER|one", 1, 0, &c) && c->type == 1 && c->persist == 2 && c->size == 5 && !memcmp(c->blob, "a\0b\0c", 5) && same(c->target, u"Game|user|One") && same(c->user, u"player") && !c->comment && !c->alias);
    assert(c->attrs == 2 && same(c->attr[0].word, u"first") && c->attr[0].size == 3 && !memcmp(c->attr[0].value, "xyz", 3) && same(c->attr[1].word, u"second") && !c->attr[1].size && c->written > 130000000000000000ull); FREE(c);
    assert(LIST(u"game|*", 0, &n, &l) && n == 2 && same(l[0]->target, u"Game|user|One") && same(l[1]->target, u"Game|user|Two") && l[1]->size == 2560 && l[1]->blob[2559] == 7 && !l[1]->user); FREE(l);
    assert(LIST(0, 0, &n, &l) && n == 3); FREE(l); assert(LIST(u"other", 0, &n, &l) && n == 1); FREE(l); LAST = 0; assert(!LIST(u"game", 0, &n, &l) && LAST == 1168 && !n && !l); LAST = 0; assert(!LIST(u"game", 1, &n, &l) && LAST == 1004); }
int main(int argc, char **v) {
    pthread_key_create(&g_key, 0); pthread_setspecific(g_key, teb); uint32_t n; cred *c, **l; static uint8_t big[2561]; big[2559] = 7;
    if (!strcmp(v[1], "again")) {
        there(); LAST = 0; assert(!READ(u"for now", 1, 0, &c) && LAST == 1168);          /* CRED_PERSIST_SESSION went with its process */
        assert(DELETE(u"GAME|user|one", 1, 0)); LAST = 0; assert(!DELETE(u"Game|user|One", 1, 0) && LAST == 1168 && !READ(u"Game|user|One", 1, 0, &c)); puts("passed"); return 0; }
    LAST = 0; assert(!READ(u"Game|user|One", 1, 0, &c) && !c && LAST == 1168); LAST = 0; assert(!LIST(0, 0, &n, &l) && LAST == 1168);
    attr a[2] = {{(uint16_t *)u"first", 0, 3, (uint8_t *)"xyz"}, {(uint16_t *)u"second", 0, 0, 0}}; cred w = {0, 1, (uint16_t *)u"Game|user|One", 0, 0, 5, (uint8_t *)"a\0b\0c", 2, 2, a, 0, (uint16_t *)u"player"};
    assert(WRITE(&w, 0)); cred two = {0, 1, (uint16_t *)u"Game|user|Two", 0, 0, 2560, big, 3}; assert(WRITE(&two, 0)); cred other = {0, 1, (uint16_t *)u"other", 0, 0, 1, big, 2}; assert(WRITE(&other, 0));
    there(); two.size = 2561; LAST = 0; assert(!WRITE(&two, 0) && LAST == 1783); w.persist = 0; LAST = 0; assert(!WRITE(&w, 0) && LAST == 87); w.persist = 2; w.target = 0; assert(!WRITE(&w, 0)); w.target = (uint16_t *)u"Game|user|One";
    w.blob = 0; w.size = 0; assert(WRITE(&w, 1)); there();                                /* CRED_PRESERVE_CREDENTIAL_BLOB */
    LAST = 0; assert(!READ(u"Game|user|One", 2, 0, &c) && LAST == 1168);                  /* a type of its own */
    cred now = {0, 1, (uint16_t *)u"for now", 0, 0, 1, big, 1}; assert(WRITE(&now, 0) && READ(u"for now", 1, 0, &c) && c->size == 1); FREE(c); puts("passed"); return 0; }
