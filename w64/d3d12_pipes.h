/* Pipelines of the Direct3D 12 layer (part of d3d12.h), made away from the program's threads.
   Metal takes 5 to 50 ms for a new one. A program may ask for it in the middle of play, on the thread that draws, so
   Create*PipelineState only copies the description and returns. A draw that comes before the pipeline is there is left out
   where that is safe, as in d3d11.m (may_skip) and runtime/d3d9_draw.m; every other use waits, and makes the pipeline
   itself if no other thread has started on it, so it is never later than when the program's thread made them all. */
static pthread_mutex_t g12pm = PTHREAD_MUTEX_INITIALIZER; static pthread_cond_t g12pc = PTHREAD_COND_INITIALIZER;
static _Atomic uint32_t g12left; static _Atomic int g12queued;
enum { P12_QUEUED, P12_MAKING, P12_DONE };   /* pso12.st */
enum { P12_AHEAD = 256 };                    /* made ahead at most: while a program loads thousands, its own threads make the rest */
static void free12(t12 *o);
static void hold12(t12 *o) { __sync_add_and_fetch(&o->P->hold, 1); }
static void drop12(t12 *o) { if (!__sync_sub_and_fetch(&o->P->hold, 1)) free12(o); }
/* soon: a draw already asked for it, so it does not queue behind those nobody has drawn with. Half of the processors for the
   others and a third for these: Metal compiles as many at once, and a new view asks for dozens. */
static int makers12(int soon) { int cpus = (int)NSProcessInfo.processInfo.activeProcessorCount; return soon ? MAX(2, cpus / 3) : MAX(3, cpus / 2); }
static void work12(int soon, void (^b)(void)) {
    static NSOperationQueue *q[2]; static dispatch_once_t once;
    dispatch_once(&once, ^{ for (int i = 0; i < 2; i++) { q[i] = [NSOperationQueue new]; q[i].maxConcurrentOperationCount = makers12(i); q[i].qualityOfService = NSQualityOfServiceUserInitiated; } });
    [q[soon] addOperationWithBlock:b]; }
/* why a draw waits; the log adds up each kind, so it shows which rule costs the most */
enum { W12_NO, W12_UNTESTED, W12_WRITES, W12_TARGETS, W12_COUNTED, W12_COVERS, W12_KEEPS, W12_ALL, W12_COMPUTE, W12_OTHER, W12_KINDS };
static const char *const why12s[W12_KINDS] = {"", "no depth test", "writes elsewhere", "targets not drawn every frame", "counted", "may cover the picture", "target may keep its picture", "waiting for all", "compute", "other"};
static _Atomic uint64_t g12waitns[W12_KINDS], g12waitf; static _Atomic uint32_t g12waits[W12_KINDS], g12waitn;    /* ns and how many; f, n: in this frame */
static __thread char g12rare[96];      /* the last target that was not, for the log */
static void waited12(uint64_t t0, const char *nm, int why) {
    uint64_t ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0; double ms = ns / 1e6; static _Atomic int said; g12waitns[why] += ns; g12waits[why]++; g12waitf += ns; g12waitn++;
    if (ms >= 4 && said++ < 200) fprintf(stderr, "d3d12: the program waited %.0f ms for the pipeline %s (%s%s)\n", ms, nm, why12s[why], why == W12_TARGETS ? g12rare : ""); }
static void waits12(void) {     /* every 300 frames */
    char s[400]; int w = 0; for (int i = 1; i < W12_KINDS; i++) { uint32_t n = atomic_exchange(&g12waits[i], 0); double ms = atomic_exchange(&g12waitns[i], 0) / 1e6; if (n && ms >= 1 && w < 300) w += snprintf(s + w, sizeof s - w, "%s %.0f ms for %u (%s)", w ? "," : "", ms, n, why12s[i]); }
    if (w) fprintf(stderr, "d3d12: waited for pipelines in the last 300 frames:%s\n", s); }
static void fill12(t12 *o);     /* d3d12.h: makes what o->P->want describes */
static int build12(t12 *o) {    /* 0: another thread is at it, or was */
    int queued = P12_QUEUED; if (!atomic_compare_exchange_strong(&o->P->st, &queued, P12_MAKING)) return 0;
    uint64_t was = own_maths(); @autoreleasepool { fill12(o); } back_maths(was);
    pthread_mutex_lock(&g12pm); o->P->st = P12_DONE; pthread_cond_broadcast(&g12pc); pthread_mutex_unlock(&g12pm); return 1; }
static void strides_ahead(t12 *o);
static void ahead12(t12 *o) { @autoreleasepool { if (build12(o)) strides_ahead(o); } }
static void later12(t12 *o) {
    if (g12queued >= P12_AHEAD) { build12(o); return; }
    g12queued++; hold12(o); work12(0, ^{ ahead12(o); g12queued--; drop12(o); }); }
/* The strides of the draw that waits, for gfx12 when this thread makes the pipeline: made with others, it would be made twice. */
static __thread const uint32_t *g12want;
static void await12_for(t12 *o, int why, const uint32_t *stride) {
    if (o->P->st == P12_DONE) return; g12want = stride; uint64_t t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (!build12(o)) { pthread_mutex_lock(&g12pm); while (o->P->st != P12_DONE) pthread_cond_wait(&g12pc, &g12pm); pthread_mutex_unlock(&g12pm); }
    g12want = 0; waited12(t0, o->P->nm, why); }
static void await12(t12 *o) { await12_for(o, W12_OTHER, 0); }
/* Does this shader write to a buffer or texture of its own choice? Read from the container: what it binds (PSV0) or, in
   shader model 5, declares. One that takes resources straight from the heap does not say, and counts as one that does. */
static int writes12(const uint8_t *c, uint64_t n) {
    if (!c) return 0; if (n < 32 || memcmp(c, "DXBC", 4)) return 1; uint32_t parts = RD32(c, 28); int known = 0; if (parts > 64 || 32 + 4ull * parts > n) return 1;
    for (uint32_t i = 0; i < parts; i++) {
        uint64_t at = RD32(c, 32 + 4 * i); if (at + 8 > n) return 1; const uint8_t *p = c + at + 8; uint64_t m = RD32(c, at + 4); if (at + 8 + m > n) return 1;
        if (!memcmp(p - 8, "SFI0", 4) && m >= 8 && RD32(p, 0) & 0x2000000) return 1;    /* ResourceDescriptorHeap[] */
        if (!memcmp(p - 8, "PSV0", 4)) {
            uint64_t q = m >= 4 ? 4 + (uint64_t)RD32(p, 0) : m; if (q + 4 > m) return 1; uint32_t k = RD32(p, q), sz = 0; q += 4; known = 1; if (!k) continue;
            if (q + 4 > m || (sz = RD32(p, q)) < 16 || q + 4 + (uint64_t)k * sz > m) return 1;
            for (q += 4; k--; q += sz) if (RD32(p, q) >= 6) return 1; }                /* 6 to 9: the kinds of UAV */
        if (!memcmp(p - 8, "SHEX", 4) || !memcmp(p - 8, "SHDR", 4)) {
            known = 1; for (uint64_t q = 8; q + 4 <= m;) { uint32_t t = RD32(p, q), op = t & 0x7ff, len = t >> 24 & 0x7f; if (op == 53) len = q + 8 <= m ? RD32(p, q + 4) : 0; if (!len || (op >= 156 && op <= 158)) return 1; q += 4ull * len; } } }
    return !known; }
/* Particles, lights and other effects are blended over a finished picture, often without a depth test. Without such a draw the picture
   is as it was before it. This says if a pipeline is one: every target blended with what is there, and neither depth nor stencil written.
   Only with a depth buffer, so with a scene behind it: an interface is blended too, and must not be missing. */
static int over12(const pdesc *d) {
    if (!d->ds || !d->dsv || !d->blend || !d->c[1] || (d->ds[0] && d->ds[1])) return 0;
    if (d->ds[3] && d->ds[4] >> 8 & 0xff) for (int k = 0; k < 2; k++) for (int i = 0; i < 3; i++) if (d->ds[5 + 4 * k + i] > 1) return 0;      /* 1: keep */
    int any = 0; for (uint32_t i = 0; i < d->nrt && i < 8; i++) { const uint32_t *b = d->blend + 2 + 10 * (d->blend[1] ? i : 0), *part = b + (b[9] & 7 ? 2 : 5); if (!d->fmts[i] || !(b[9] & 15)) continue;
        if (!b[0] || b[1] || (part[1] == 1 && part[2] < 4)) return 0; any = 1; }      /* what is there times 0: covered. 4, 5: the smaller or larger of both */
    return any; }
/* May this draw be left out? The rule of d3d11.m: depth-tested, into targets that are drawn again every frame or two, and
   nothing written elsewhere. Or one that is only blended over the picture (over12), if its targets begin anew each frame, or a stroke would be
   missing for good, and if it is not so small that it may be one rectangle over the whole screen. A draw that is counted (an occlusion query) is waited for, or the program would hide the object. */
static void row12(long *drawn, int *run, long f) { if (*drawn != f) { *run = *drawn && f - *drawn <= 2 ? *run + 1 : 0; *drawn = f; } }
/* Unreal places what it draws into in heaps where textures take turns, and uses another texture for the same purpose whenever its list
   of passes changes, which is just when something new comes into view. Such a texture cannot keep its picture, because others lie in the
   same memory. So it also counts as drawn every frame when others of its size and format have been, for a while. */
static int turns12(t12 *t) { if (t->mh) return 1; if (!t->in || !t->tex || t->till <= t->from) return 0; pthread_mutex_lock(&g12inmu); int n = 0; for (uint32_t i = 0; t->in && i < t->in->nhas; i++) { t12 *q = t->in->has[i]; n |= q != t && q->tex && q->from < t->till && t->from < q->till; } pthread_mutex_unlock(&g12inmu); return n; }
static int often12(t12 *t) {
    if (!t || t->shown) return t != 0;     /* the window's pictures take turns, and each is drawn anew */
    static pthread_mutex_t m = PTHREAD_MUTEX_INITIALIZER; static struct { uint64_t key; long drawn; int run; } kinds[128]; uint64_t key = fnv(t->desc + 16, 36);
    pthread_mutex_lock(&m); long f = g12frame + 1; row12(&t->drawn, &t->run, f); int r = t->run >= 3, at = 0; for (int i = 0; i < 128; i++) { if (kinds[i].key == key) { at = i; break; } if (kinds[i].drawn < kinds[at].drawn) at = i; }
    if (kinds[at].key != key) { kinds[at].key = key; kinds[at].drawn = 0; } row12(&kinds[at].drawn, &kinds[at].run, f); int k = kinds[at].run; pthread_mutex_unlock(&m);
    if (r) return 1; int turns = turns12(t); if (turns && k >= 10) return 1;
    snprintf(g12rare, sizeof g12rare, ": %llux%u, format %u, %s, %d and %d frames", (unsigned long long)RD64(t->desc, 16), RD32(t->desc, 24), RD32(t->desc, 32), turns ? "takes turns" : "alone", t->run, k); return 0; }
/* When a level or a new graphics setting begins, every target is new, and the first frame asks for hundreds of pipelines at once. To
   wait for all stops the game for seconds. But a picture of the shape of the screen, with a depth buffer, is the view itself and is drawn
   every frame; one kept for later, such as a shadow map or a reflection, is square or small. So such a draw waits only for the first half
   second of it, in which a few pipelines are made without a trace, and is left out after that. */
static _Atomic uint32_t g12screen[2];      /* the swap chain's size */
static int screen12(t12 *t) {
    int64_t w = RD64(t->desc, 16), h = RD32(t->desc, 24), W = g12screen[0], H = g12screen[1]; if (!w || !h || !W || !H || W == H || t->desc[28] != 1 || t->desc[29]) return 0;
    return 3 * h >= H && llabs(w * H - h * W) <= 2 * MAX(W, H); }
static int patient12(void) {      /* 1: in the first half second since draws began to ask, after two seconds in which none did */
    static pthread_mutex_t m = PTHREAD_MUTEX_INITIALIZER; static uint64_t from, last; uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW); pthread_mutex_lock(&m);
    if (!last || now - last > 2000000000) from = now; last = now; int r = now - from < 500000000; pthread_mutex_unlock(&m); return r; }
static int fresh12(t12 *t) { return t && (t->shown || (t->cleared && g12frame + 1 - t->cleared <= 2) || turns12(t)); }
static void count12(lst *L) {      /* every target, whatever the first one says */
    if (L->counted) return; L->counted = 1; L->often = L->hasds && L->ds.tex; for (int i = 0; i < L->nrt; i++) if (L->rt[i].tex) L->often &= often12(L->rt[i].res); if (L->often) L->often = often12(L->ds.res); else if (L->hasds) often12(L->ds.res);
    L->screen = L->hasds && L->ds.tex && screen12(L->ds.res); for (int i = 0; i < L->nrt; i++) if (L->rt[i].tex) L->screen &= screen12(L->rt[i].res); }
static int why12(t12 *l) {         /* W12_NO: it may */
    static int wait = -1; if (wait < 0) wait = getenv("W64_WAIT_SHADERS") && atoi(getenv("W64_WAIT_SHADERS"));
    lst *L = l->L; count12(L); struct pso12 *p = L->pso->P; if (wait) return W12_ALL; if (!p->tested && !p->over) return W12_UNTESTED; if (p->writes) return W12_WRITES;
    if (L->vis && L->vismode) return W12_COUNTED; if (!L->often && (!L->screen || patient12())) return W12_TARGETS; if (p->tested) return W12_NO; if (L->few) return W12_COVERS;
    for (int i = 0; i < L->nrt; i++) if (L->rt[i].tex && !fresh12(L->rt[i].res)) return W12_KEEPS; return W12_NO; }
static void strides_of(lst *L, uint32_t slots, uint32_t *st) { for (int i = 0; i < 32; i++) st[i] = slots >> i & 1 ? L->vb[i].stride : 0; }
static int need12(t12 *l) {        /* 1: the list's pipeline is there. 0: leave the draw out */
    t12 *o = l->L->pso; struct pso12 *p = o->P; if (p->st == P12_DONE) return 1; int why = why12(l); if (why) { uint32_t st[32]; strides_of(l->L, ~0u, st); await12_for(o, why, st); return 1; }
    g12left++; if (p->st == P12_QUEUED && !atomic_exchange(&p->hot, 1)) { hold12(o); work12(1, ^{ ahead12(o); drop12(o); }); } return 0; }
/* The vertex strides come with the draw and not with the pipeline, so one that differs from the packed layout needs another
   Metal pipeline. Which strides a pipeline was drawn with is kept in a file, and the next launch makes those with it. */
typedef struct { uint32_t magic, stride[32], pad; uint64_t key, sum; } stride_rec;
#define STRIDE_MAGIC 0x32313153u
#define STRIDE_MAX 8192
static NSMutableDictionary *g12strides;    /* pipeline key -> set of strides; g12pm */
static uint32_t g12nstrides;
static const char *stride_file(void) {
    static char p[1100]; static dispatch_once_t once; dispatch_once(&once, ^{
#if TARGET_OS_IOS
    NSString *dir = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject; if (!dir) return;
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil]; snprintf(p, sizeof p, "%s/Direct3D 12 strides.cache", dir.fileSystemRepresentation);
#else
    const char *dir = getenv("W64_LEARN_DIR"); if (dir) snprintf(p, sizeof p, "%s/strides12.cache", dir);
#endif
    }); return p[0] ? p : 0; }
static uint64_t stride_sum(const stride_rec *r) { return fnv(r, offsetof(stride_rec, sum)); }
static int stride_know(uint64_t key, const uint32_t *st) {   /* g12pm held; 1: new */
    NSNumber *k = @(key); NSData *d = [NSData dataWithBytes:st length:128]; NSMutableSet *s = g12strides[k]; if (!s) g12strides[k] = s = [NSMutableSet set]; if ([s containsObject:d]) return 0; [s addObject:d]; g12nstrides++; return 1; }
static void strides_read(void) {
    static dispatch_once_t once; dispatch_once(&once, ^{ @autoreleasepool {
        pthread_mutex_lock(&g12pm); g12strides = [NSMutableDictionary new]; NSString *path = stride_file() ? [NSString stringWithUTF8String:stride_file()] : nil; NSData *f = path ? [NSData dataWithContentsOfFile:path] : nil; NSMutableData *good = [NSMutableData data];
        for (size_t i = 0; i < f.length / sizeof(stride_rec) && i < STRIDE_MAX; i++) { stride_rec r; memcpy(&r, (const char *)f.bytes + i * sizeof r, sizeof r); if (r.magic == STRIDE_MAGIC && r.sum == stride_sum(&r) && stride_know(r.key, r.stride)) [good appendBytes:&r length:sizeof r]; }
        if (good.length != f.length) [good writeToFile:path atomically:YES];      /* cut short, damaged or of another version: keep what is whole */
        pthread_mutex_unlock(&g12pm); if (g12nstrides) fprintf(stderr, "d3d12: %u vertex strides known from earlier runs\n", g12nstrides); } }); }
static void stride_remember(struct pso12 *p, const uint32_t *st) {
    if (!p->key) return; strides_read(); stride_rec r = {STRIDE_MAGIC}; memcpy(r.stride, st, 128); r.key = p->key; r.sum = stride_sum(&r);
    pthread_mutex_lock(&g12pm); if (g12nstrides < STRIDE_MAX && stride_know(p->key, st) && stride_file()) { int fd = open(stride_file(), O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0644); if (fd >= 0) { (void)!write(fd, &r, sizeof r); close(fd); } } pthread_mutex_unlock(&g12pm); }
static id<MTLRenderPipelineState> vmake12(struct pso12 *p, const uint32_t *stride);     /* d3d12.h; retained */
/* The strides to make a pipeline with first, in p->stride0: those of the draw that waits for it, of an earlier run, or that
   the last pipeline with the same vertex layout was drawn with. Programs keep one stride for a layout, and the packed one is
   often not it. */
static NSMutableDictionary *g12layouts;    /* layout -> strides; g12pm */
static NSNumber *layout12(const struct pso12 *p) { return @(fnv(p->el, sizeof *p->el * p->nel)); }
static void stride_drawn(struct pso12 *p, const uint32_t *st) { NSData *d = [NSData dataWithBytes:st length:128]; pthread_mutex_lock(&g12pm); if (!g12layouts) g12layouts = [NSMutableDictionary new]; g12layouts[layout12(p)] = d; pthread_mutex_unlock(&g12pm); }
static void stride_first(struct pso12 *p) {
    if (!p->nel) return; if (g12want) { for (int i = 0; i < 32; i++) p->stride0[i] = p->slots >> i & 1 ? g12want[i] : 0; return; }
    if (!p->key) return; strides_read(); pthread_mutex_lock(&g12pm); NSData *d = [g12strides[@(p->key)] anyObject] ?: g12layouts[layout12(p)]; if (d) memcpy(p->stride0, d.bytes, 128); pthread_mutex_unlock(&g12pm); }
static void vstore12(struct pso12 *p, const uint32_t *st, NSData *key) {
    uint64_t was = own_maths(); id<MTLRenderPipelineState> r = vmake12(p, st); back_maths(was); pthread_mutex_lock(&g12pm); p->var[key] = r ? r : (id)NSNull.null; pthread_cond_broadcast(&g12pc); pthread_mutex_unlock(&g12pm);
    if (r) stride_remember(p, st); [r release]; }
/* The pipeline for these strides. skip: when it is not there, have it made and return nil. In p->var it is, until then,
   @NO: asked for (whoever needs it first may make it), @YES: being made, and NSNull when Metal refuses it. */
static id<MTLRenderPipelineState> vary12(t12 *o, const uint32_t *stride, int why) {     /* W12_NO: skip */
    int skip = !why; struct pso12 *p = o->P; if (p->rps && !memcmp(stride, p->stride0, sizeof p->stride0)) return p->rps;
    NSData *key = [NSData dataWithBytes:stride length:128]; uint64_t t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW); pthread_mutex_lock(&g12pm); id r = p->var[key]; int mine = 0, other = 0;
    if (skip) { if (!r) p->var[key] = @NO; }
    else if (!r || r == (id)@NO) { p->var[key] = @YES; mine = 1; }
    else while ((r = p->var[key]) == (id)@YES) { other = 1; pthread_cond_wait(&g12pc, &g12pm); }
    pthread_mutex_unlock(&g12pm);
    if (mine) { vstore12(p, stride, key); pthread_mutex_lock(&g12pm); r = p->var[key]; pthread_mutex_unlock(&g12pm); }
    if (mine || other) waited12(t0, p->nm, why);
    if (skip && !r) { hold12(o); work12(1, ^{ @autoreleasepool { pthread_mutex_lock(&g12pm); int go = p->var[key] == (id)@NO; if (go) p->var[key] = @YES; pthread_mutex_unlock(&g12pm); if (go) vstore12(p, key.bytes, key); drop12(o); } }); }
    return !r || r == (id)@NO || r == (id)@YES || r == NSNull.null ? nil : r; }
static id<MTLRenderPipelineState> variant(t12 *o, const uint32_t *stride) { return vary12(o, stride, W12_OTHER); }
void strides_ahead(t12 *o) {     /* those an earlier run drew with, on the thread that made the pipeline */
    struct pso12 *p = o->P; if (!p->key || !p->ok) return; strides_read(); pthread_mutex_lock(&g12pm); NSArray *s = [g12strides[@(p->key)] allObjects]; pthread_mutex_unlock(&g12pm);
    for (NSUInteger i = 0; i < s.count && i < 8; i++) { if (!memcmp([s[i] bytes], p->stride0, 128)) continue; pthread_mutex_lock(&g12pm); int go = !p->var[s[i]]; if (go) p->var[s[i]] = @YES; pthread_mutex_unlock(&g12pm); if (go) vstore12(p, [s[i] bytes], s[i]); } }
