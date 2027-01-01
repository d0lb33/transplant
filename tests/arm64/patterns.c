/* Code of the kinds that games spend their time in, each in a function of its own (patterns.py times them as translated
   code and as code made for ARM64). No library and no system call, so that only the translation is measured. */
#include <stdint.h>
#ifdef _WIN32
#define API __declspec(dllexport)
int _fltused;
#else
#define API
#endif
#define FAR __attribute__((noinline))
typedef uint8_t u8; typedef uint16_t u16; typedef uint32_t u32; typedef uint64_t u64; typedef int32_t i32;
typedef float f4 __attribute__((vector_size(16))); typedef i32 i4 __attribute__((vector_size(16)));
void *memset(void *d, int v, __SIZE_TYPE__ n) { u8 *p = d; while (n--) { *p++ = (u8)v; __asm__("" : : : "memory"); } return d; }
void *memcpy(void *d, const void *s, __SIZE_TYPE__ n) { u8 *p = d; const u8 *q = s; while (n--) { *p++ = *q++; __asm__("" : : : "memory"); } return d; }

enum { N = 4096 };
static u32 seed; static u32 rnd(void) { seed = seed * 1664525u + 1013904223u; return seed >> 8; }
static u8 bytes[65536]; static u32 words[N], work[N]; static float flo[N];
static u32 bits(float f) { union { float f; u32 u; } v = {f}; return v.u; }

/* ---- whole numbers */
API u32 mix(u32 n) { u32 h = 2166136261u; for (u32 k = 0; k < n; k++) for (u32 i = 0; i < 1024; i += 4) { u32 v = *(u32 *)(bytes + i); v *= 0xcc9e2d51u; v = v << 15 | v >> 17; h ^= v * 0x1b873593u; h = (h << 13 | h >> 19) * 5 + 0xe6546b64u; } return h; }
API u32 sort(u32 n) { u32 s = 0; for (u32 k = 0; k < n; k++) { for (int i = 0; i < 128; i++) work[i] = words[(i + k) & (N - 1)]; for (int g = 40; g; g = g == 1 ? 0 : g / 3) for (int i = g; i < 128; i++) { u32 v = work[i]; int j = i; for (; j >= g && work[j - g] > v; j -= g) work[j] = work[j - g]; work[j] = v; } s += work[k & 127]; } return s; }
API u32 divide(u32 n) { u32 s = 0; for (u32 k = 0; k < n; k++) for (u32 i = 0; i < 128; i++) { u32 d = (words[i] & 1023) + 1; s += words[i + 128] / d + (u32)((i32)words[i + 256] % (i32)d); } return s; }
API u32 wide(u32 n) { u64 a = 0x123456789abcdefull, b = 0xfedcba987654321ull; for (u32 k = 0; k < n; k++) for (u32 i = 0; i < 128; i++) { a += b * (words[i] | 1); b = (b << 7 | b >> 57) - a; a ^= a >> 29; } return (u32)(a ^ a >> 32 ^ b); }
API u32 text(u32 n) { u32 s = 0; for (u32 k = 0; k < n; k++) { const u8 *p = bytes + 32768 + (k & 63), *e = p + 512; u32 w = 0; while (p < e) { u8 c = *p++; if (c >= 'A' && c <= 'Z') c += 32; if (c == ' ' || c == '\n') { s += w; w = 0; } else w = w * 31 + c; } } return s; }
API u32 copy(u32 n) { u64 *d = (u64 *)(bytes + 8192), *q = (u64 *)bytes; for (u32 k = 0; k < n; k++) { for (u32 i = 0; i < 256; i += 4) { u64 a = q[i], b = q[i + 1], c = q[i + 2], e = q[i + 3]; d[i] = a; d[i + 1] = b; d[i + 2] = c; d[i + 3] = e; } __asm__("" : : : "memory"); } return (u32)d[n & 255]; }

/* ---- pointers and branches */
typedef struct node { struct node *l, *r; u32 key, val; } node;
static node nodes[N]; static node *root;
API u32 tree(u32 n) { u32 s = 0; for (u32 k = 0; k < n; k++) for (u32 i = 0; i < 64; i++) { u32 key = words[(k * 7 + i) & (N - 1)]; node *t = root; while (t && t->key != key) t = key < t->key ? t->l : t->r; s += t ? t->val : 1; } return s; }
typedef struct item { struct item *next; u32 v, used; } item;
static item items[1024]; static item *freed;
API u32 lists(u32 n) { u32 s = 0; for (u32 k = 0; k < n; k++) { item *head = 0; for (u32 i = 0; i < 64; i++) { item *t = freed; freed = t->next; t->v = k + i; t->used = 1; t->next = head; head = t; } while (head) { item *t = head; head = t->next; s += t->v; t->used = 0; t->next = freed; freed = t; } } return s; }
static u8 code[256];
API u32 interpret(u32 n) { u32 r[8] = {1, 2, 3, 4, 5, 6, 7, 8}; for (u32 k = 0; k < n; k++) for (u32 pc = 0; pc < 256; pc += 2) { u32 op = code[pc], a = code[pc + 1] & 7, b = code[pc + 1] >> 4 & 7;
    switch (op & 15) { case 0: r[a] += r[b]; break; case 1: r[a] -= r[b]; break; case 2: r[a] ^= r[b]; break; case 3: r[a] = r[b] * 3; break; case 4: r[a] = words[r[b] & 1023]; break; case 5: work[r[b] & 1023] = r[a]; break;
    case 6: if (r[a] > r[b]) r[a]--; break; case 7: r[a] >>= 1; break; case 8: r[a] <<= 2; break; case 9: r[a] |= 1; break; case 10: r[a] = ~r[b]; break; case 11: r[a] &= r[b]; break; case 12: if (!(r[a] & 1)) r[b]++; break; case 13: r[a] = op; break; case 14: r[a] += 7; break; default: r[a] = r[b]; } } return r[0] ^ r[3] ^ r[7]; }

/* ---- calls */
typedef struct thing thing; struct thing { u32 (*const *vt)(thing *, u32); u32 a, b; float x, y; };
static FAR u32 v0(thing *t, u32 k) { return t->a += k; } static FAR u32 v1(thing *t, u32 k) { return t->b ^= k; } static FAR u32 v2(thing *t, u32 k) { t->x += 1; return t->a + k; } static FAR u32 v3(thing *t, u32 k) { return t->a > k ? t->b : t->a; }
static u32 (*const vts[4][1])(thing *, u32) = {{v0}, {v1}, {v2}, {v3}}; static thing things[256];
API u32 methods(u32 n) { u32 s = 0; for (u32 k = 0; k < n; k++) for (u32 i = 0; i < 256; i++) s += things[i].vt[0](things + i, k); return s; }
static FAR u32 fib(u32 n) { return n < 2 ? n : fib(n - 1) + fib(n - 2); }
API u32 recurse(u32 n) { u32 s = 0; for (u32 k = 0; k < n; k++) s += fib(12 + (k & 1)); return s; }
typedef struct { float x, y, z; } v3f; typedef struct { float x, y, z, w; } quat;
static FAR v3f turn(const quat *q, const v3f *v) { float tx = 2 * (q->y * v->z - q->z * v->y), ty = 2 * (q->z * v->x - q->x * v->z), tz = 2 * (q->x * v->y - q->y * v->x); v3f r = {v->x + q->w * tx + (q->y * tz - q->z * ty), v->y + q->w * ty + (q->z * tx - q->x * tz), v->z + q->w * tz + (q->x * ty - q->y * tx)}; return r; }
static v3f pts[256]; static quat spin = {.1f, .2f, .3f, .927f};
API u32 rotate(u32 n) { v3f s = {0, 0, 0}; for (u32 k = 0; k < n; k++) for (u32 i = 0; i < 128; i++) { v3f r = turn(&spin, pts + i); s.x += r.x; s.y += r.y; s.z += r.z; } return bits(s.x) ^ bits(s.y) ^ bits(s.z); }

/* ---- as C# becomes C++ (il2cpp): an array is an object, every index and every object is checked */
typedef struct { void *klass, *monitor; u32 len; float v[1024]; } farray; typedef struct { void *klass, *monitor; farray *px, *vel; float scale; u32 hits; } comp;
static farray fa, fb; static comp obj = {0, 0, &fa, &fb, .5f, 0}; static FAR void thrown(void) { seed++; __asm__(""); }
API u32 csharp(u32 n) { comp *t = &obj; float s = 0; for (u32 k = 0; k < n; k++) for (i32 i = 0; i < 256; i++) { farray *p = t->px; if (!p) thrown(); if ((u32)i >= p->len) thrown(); farray *q = t->vel; if (!q) thrown(); if ((u32)i >= q->len) thrown(); float a = p->v[i] + q->v[i] * t->scale; if (a > 100) { a -= 200; t->hits++; } p->v[i] = a; __asm__("" : : : "memory"); s += a; } return bits(s) ^ t->hits; }
static u32 count; API u32 atomics(u32 n) { for (u32 k = 0; k < n; k++) for (u32 i = 0; i < 64; i++) { __sync_fetch_and_add(&count, 1); __sync_val_compare_and_swap(&count, 7, 9); } return count; }

/* ---- math */
static float fade(float t) { return t * t * t * (t * (t * 6 - 15) + 10); } static float mixf(float a, float b, float t) { return a + t * (b - a); } static float grad(u32 h, float x, float y) { float u = h & 1 ? x : y, v = h & 2 ? y : x; return (h & 4 ? -u : u) + (h & 8 ? -v : v); }
API u32 noise(u32 n) { float s = 0; for (u32 k = 0; k < n; k++) for (u32 i = 0; i < 64; i++) { float x = flo[i] + k * .01f, y = flo[i + 64]; i32 xi = (i32)x, yi = (i32)y; x -= xi; y -= yi; u32 a = bytes[xi & 255] + yi, b = bytes[(xi + 1) & 255] + yi; float u = fade(x), v = fade(y); s += mixf(mixf(grad(bytes[a & 255], x, y), grad(bytes[b & 255], x - 1, y), u), mixf(grad(bytes[(a + 1) & 255], x, y - 1), grad(bytes[(b + 1) & 255], x - 1, y - 1), u), v); } return bits(s); }
typedef struct { double x, y, z, vx, vy, vz, m; } body; static body sky[5];
API u32 bodies(u32 n) { for (u32 k = 0; k < n; k++) { for (int i = 0; i < 5; i++) for (int j = i + 1; j < 5; j++) { double dx = sky[i].x - sky[j].x, dy = sky[i].y - sky[j].y, dz = sky[i].z - sky[j].z, d = dx * dx + dy * dy + dz * dz + .01, m = .01 / (d * __builtin_sqrt(d)); sky[i].vx -= dx * sky[j].m * m; sky[i].vy -= dy * sky[j].m * m; sky[i].vz -= dz * sky[j].m * m; sky[j].vx += dx * sky[i].m * m; sky[j].vy += dy * sky[i].m * m; sky[j].vz += dz * sky[i].m * m; } for (int i = 0; i < 5; i++) { sky[i].x += .01 * sky[i].vx; sky[i].y += .01 * sky[i].vy; sky[i].z += .01 * sky[i].vz; } } return bits((float)(sky[0].x + sky[1].y + sky[4].vz)); }
typedef struct { f4 r[4]; } mat; static mat ma, mb, mc[16];
#define ALL(v, i) __builtin_shufflevector(v, v, i, i, i, i)
API u32 matrices(u32 n) { for (u32 k = 0; k < n; k++) for (u32 j = 0; j < 16; j++) { mat *o = mc + j, *a = mc + ((j + 1) & 15); for (int i = 0; i < 4; i++) { f4 v = a->r[i]; o->r[i] = (ALL(v, 0) * mb.r[0] + ALL(v, 1) * mb.r[1] + ALL(v, 2) * mb.r[2] + ALL(v, 3) * mb.r[3]); } } return bits(mc[3].r[1][2]) ^ bits(mc[9].r[3][0]); }
static f4 planes[24], centers[64];
API u32 cull(u32 n) { u32 s = 0; for (u32 k = 0; k < n; k++) for (u32 i = 0; i < 64; i++) { f4 c = centers[i], x = ALL(c, 0), y = ALL(c, 1), z = ALL(c, 2), w = ALL(c, 3); i4 in = {-1, -1, -1, -1}; for (int p = 0; p < 2; p++) { f4 d = x * planes[p * 4] + y * planes[p * 4 + 1] + z * planes[p * 4 + 2] + planes[p * 4 + 3]; in &= d > -w; } i4 b = in & (i4){1, 2, 4, 8}; b |= __builtin_shufflevector(b, b, 2, 3, 0, 1); b |= __builtin_shufflevector(b, b, 1, 0, 3, 2); s += b[0] == 15 ? k : 1; } return s; }

API u32 setup(u32 n) { (void)n; seed = 7; for (u32 i = 0; i < 65536; i++) bytes[i] = i < 32768 ? (u8)rnd() : " etaoin shrdluETAOIN\n"[rnd() % 21]; for (u32 i = 0; i < N; i++) { words[i] = rnd() * 251; flo[i] = (float)(rnd() % 20000) / 100; } for (int i = 0; i < 256; i++) code[i] = (u8)rnd();
    root = 0; for (u32 i = 0; i < N; i++) { node *t = nodes + i, **at = &root; t->l = t->r = 0; t->key = words[i]; t->val = i; while (*at && (*at)->key != t->key) at = t->key < (*at)->key ? &(*at)->l : &(*at)->r; if (!*at) *at = t; }
    freed = 0; for (int i = 0; i < 1024; i++) { items[i].next = freed; freed = items + i; } for (int i = 0; i < 256; i++) { things[i].vt = vts[rnd() & 3]; things[i].a = rnd(); things[i].b = rnd(); things[i].x = 0; pts[i].x = flo[i]; pts[i].y = flo[i + 1]; pts[i].z = flo[i + 2]; }
    fa.len = fb.len = 1024; for (int i = 0; i < 1024; i++) { fa.v[i] = flo[i]; fb.v[i] = flo[i + 1024] / 50; } obj.hits = 0; count = 0;
    for (int i = 0; i < 5; i++) { sky[i].x = flo[i]; sky[i].y = flo[i + 5]; sky[i].z = flo[i + 10]; sky[i].vx = sky[i].vy = sky[i].vz = 0; sky[i].m = i + 1; }
    for (int i = 0; i < 4; i++) { mb.r[i] = (f4){i == 0, i == 1, i == 2, i == 3}; for (int j = 0; j < 16; j++) mc[j].r[i] = (f4){flo[i + j], 1, 2, flo[j]}; } for (int i = 0; i < 64; i++) centers[i] = (f4){flo[i] - 100, flo[i + 1] - 100, flo[i + 2] - 100, 5}; for (int i = 0; i < 24; i++) planes[i] = (f4){flo[i] / 100 - 1, flo[i + 9] / 100 - 1, .5f, -.5f}; return root->val; }
#ifdef _WIN32
int start(void) { return 0; }
#else
#define KERNELS(X) X(mix) X(sort) X(divide) X(wide) X(text) X(copy) X(tree) X(lists) X(interpret) X(methods) X(recurse) X(rotate) X(csharp) X(atomics) X(noise) X(bodies) X(matrices) X(cull)
#endif
