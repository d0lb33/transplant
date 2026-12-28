/* Render pipelines of the Direct3D 11 layer (w64/d3d11.m), by what they are made from and not by the program's objects.
   Metal takes 5 to 50 ms for a new one, at the first draw that needs it, and which ones a program needs is only known by
   running it. So each one made is added to a file, and the next launch makes them again on other threads while the program
   still loads. runtime/d3d9_draw.m does the same for Direct3D 9. Shaders are named and not stored: they come from the
   app's library or, in the desktop Mac app, from the learn folder. */
#include "../runtime/small_formats.h"
typedef struct { char sem[32]; uint32_t idx, fmt, slot, off, cls, step; } pelem;
typedef struct { char vs[64], ps[64]; pelem el[32]; uint32_t nel, st[16], f[9], smp, tc, blend, bl[66]; } pipe11;   /* no padding: it is compared as bytes */
typedef struct { uint32_t magic, size; uint64_t sum; pipe11 d; } pipe_rec;
#define PIPE_MAGIC 0x31503131u
#define PIPE_MAX 8192
static pthread_mutex_t g_warm_lock = PTHREAD_MUTEX_INITIALIZER;
static NSMutableDictionary *g_warm;     /* pipe11 -> pipeline, or NSNull: known and not ready */
static MTLRenderPipelineDescriptor *pipe_descriptor(const pipe11 *k, id<MTLFunction> vf, id<MTLFunction> pf, NSArray *attr) {
    MTLRenderPipelineDescriptor *d = [[MTLRenderPipelineDescriptor new] autorelease]; uint32_t small = 0; for (int i = 0; i < 8; i++) small |= small_kind((MTLPixelFormat)k->f[i]) << 2 * i; d.vertexFunction = vf; d.fragmentFunction = small_for(pf, small); d.rasterSampleCount = k->smp; d.inputPrimitiveTopology = (MTLPrimitiveTopologyClass)k->tc;
    MTLVertexDescriptor *v = [MTLVertexDescriptor vertexDescriptor]; uint32_t used = 0;
    for (NSArray *a in attr) {
        const pelem *e = 0; for (uint32_t i = 0; i < k->nel && !e; i++) if (!strcasecmp(k->el[i].sem, [a[0] UTF8String]) && k->el[i].idx == [a[1] unsignedIntValue]) e = &k->el[i];
        if (!e || e->slot > 15) { fprintf(stderr, "d3d11: %s reads %s%d, not in the input layout\n", k->vs, [a[0] UTF8String], [a[1] intValue]); continue; }
        uint32_t s = e->slot, r = [a[2] unsignedIntValue], st = k->st[s];
        v.attributes[r].format = vfas(e->fmt, a.count > 3 ? a[3] : nil); v.attributes[r].offset = e->off; v.attributes[r].bufferIndex = 30 - s;
        if (used >> s & 1) continue;
        used |= 1u << s; MTLVertexBufferLayoutDescriptor *l = v.layouts[30 - s]; int still = !st || (e->cls && !e->step);
        l.stride = st ? st : 256; l.stepFunction = still ? MTLVertexStepFunctionConstant : e->cls ? MTLVertexStepFunctionPerInstance : MTLVertexStepFunctionPerVertex; l.stepRate = still ? 0 : e->cls ? e->step : 1; }
    if (used) d.vertexDescriptor = v;
    for (int i = 0; i < 8; i++) if (k->f[i]) {
        MTLRenderPipelineColorAttachmentDescriptor *c = d.colorAttachments[i]; c.pixelFormat = (MTLPixelFormat)k->f[i]; if (!k->blend) continue;
        const uint32_t *b = k->bl + 2 + 8 * (k->bl[1] ? i : 0); uint32_t m = b[7] & 15;
        c.writeMask = (m & 1 ? MTLColorWriteMaskRed : 0) | (m & 2 ? MTLColorWriteMaskGreen : 0) | (m & 4 ? MTLColorWriteMaskBlue : 0) | (m & 8 ? MTLColorWriteMaskAlpha : 0);
        if (b[0]) { c.blendingEnabled = YES; c.sourceRGBBlendFactor = bfac(b[1], 0); c.destinationRGBBlendFactor = bfac(b[2], 0); c.rgbBlendOperation = (MTLBlendOperation)(b[3] - 1); c.sourceAlphaBlendFactor = bfac(b[4], 1); c.destinationAlphaBlendFactor = bfac(b[5], 1); c.alphaBlendOperation = (MTLBlendOperation)(b[6] - 1); } }
    if (k->blend) d.alphaToCoverageEnabled = k->bl[0] != 0;
    if (k->f[8]) { d.depthAttachmentPixelFormat = (MTLPixelFormat)k->f[8]; if (k->f[8] == MTLPixelFormatDepth32Float_Stencil8) d.stencilAttachmentPixelFormat = (MTLPixelFormat)k->f[8]; }
    return d; }
static const char *pipe_file(void) {
    static char p[1100]; if (p[0]) return p;
#if TARGET_OS_IOS
    NSString *dir = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject; if (!dir) return 0;
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil]; snprintf(p, sizeof p, "%s/Direct3D 11 pipelines.cache", dir.fileSystemRepresentation);
#else
    const char *dir = getenv("W64_LEARN_DIR"); if (!dir) return 0; snprintf(p, sizeof p, "%s/pipelines.cache", dir);
#endif
    return p; }
static pipe_rec pipe_record(const void *d) { pipe_rec r; memset(&r, 0, sizeof r); r.magic = PIPE_MAGIC; r.size = sizeof(pipe11); memcpy(&r.d, d, sizeof(pipe11)); r.sum = fnv((void *)&r.d, sizeof(pipe11)); return r; }
/* a function and what it binds, for a thread that has only its name */
static id<MTLFunction> pipe_function(const char *name, id *bind) {
    NSString *s = [NSString stringWithUTF8String:name]; id<MTLFunction> f = [[g_lib newFunctionWithName:s] autorelease]; if (f) { *bind = g_bind[s]; return f; }
#if !TARGET_OS_IOS
    if (!strstr(name, "__")) { NSArray *m = made_here(name, 0, 0, 0, 0, 0, 1); if (m.count && m[0] != NSNull.null) { *bind = m[1]; return m[0]; } }
#endif
    return nil; }
static void pipes_ahead(void) {
    if (g_warm) return; g_warm = [NSMutableDictionary new]; if (!pipe_file()) return;
    NSString *path = [NSString stringWithUTF8String:pipe_file()]; NSMutableArray *todo = [NSMutableArray new];
    @autoreleasepool {
        NSData *file = [NSData dataWithContentsOfFile:path]; size_t n = file.length / sizeof(pipe_rec); int bad = file.length % sizeof(pipe_rec) != 0; const pipe_rec *r = file.bytes;
        for (size_t i = 0; i < n && i < PIPE_MAX; i++) {
            const pipe11 *d = &r[i].d; if (r[i].magic != PIPE_MAGIC || r[i].size != sizeof(pipe11) || r[i].sum != fnv((void *)d, sizeof(pipe11)) || d->vs[63] || d->ps[63] || d->nel > 32) { bad = 1; continue; }
            NSData *key = [NSData dataWithBytes:d length:sizeof(pipe11)]; if (!g_warm[key]) { g_warm[key] = NSNull.null; [todo addObject:key]; } }
        if (bad) {      /* cut short, damaged or of another version: keep the records that are whole */
            NSMutableData *good = [NSMutableData data]; for (NSData *key in todo) { pipe_rec q = pipe_record(key.bytes); [good appendBytes:&q length:sizeof q]; } [good writeToFile:path atomically:YES]; } }
    if (!todo.count) { [todo release]; return; }
    fprintf(stderr, "d3d11: preparing %lu pipelines from earlier runs\n", (unsigned long)todo.count);
    double t0 = CACurrentMediaTime(); static _Atomic uint32_t next, made; dispatch_group_t grp = dispatch_group_create(); dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_UTILITY, 0);
    for (int w = 0; w < 2; w++) dispatch_group_async(grp, q, ^{      /* few and of low priority: the program loads at the same time */
        for (uint32_t i; (i = next++) < todo.count;) @autoreleasepool {
            NSData *key = todo[i]; const pipe11 *k = key.bytes; pthread_mutex_lock(&g_warm_lock); int have = g_warm[key] != (id)NSNull.null; pthread_mutex_unlock(&g_warm_lock); if (have) continue;
            id bind = nil, other = nil; id<MTLFunction> vf = pipe_function(k->vs, &bind), pf = k->ps[0] ? pipe_function(k->ps, &other) : nil; if (!vf || !bind || (k->ps[0] && !pf)) continue;
            id<MTLRenderPipelineState> p = [g_dev newRenderPipelineStateWithDescriptor:pipe_descriptor(k, vf, pf, bind[@"attr"]) error:nil]; if (!p) continue;
            pthread_mutex_lock(&g_warm_lock); if (g_warm[key] == (id)NSNull.null) g_warm[key] = p; pthread_mutex_unlock(&g_warm_lock); [p release]; made++; } });
    dispatch_group_notify(grp, q, ^{ fprintf(stderr, "d3d11: %u of %lu pipelines ready after %.1f s\n", (unsigned)made, (unsigned long)todo.count, CACurrentMediaTime() - t0); [todo release]; });
    dispatch_release(grp); }
static id<MTLRenderPipelineState> pipe_ready(NSData *key) { pthread_mutex_lock(&g_warm_lock); id p = [g_warm[key] retain]; pthread_mutex_unlock(&g_warm_lock); if (p == NSNull.null) { [p release]; p = nil; } return p; }   /* retained */
static void pipe_remember(NSData *key, id<MTLRenderPipelineState> p) {
    pthread_mutex_lock(&g_warm_lock); int known = g_warm[key] != nil; size_t n = g_warm.count; g_warm[key] = p; pthread_mutex_unlock(&g_warm_lock);
    if (known || n >= PIPE_MAX || !pipe_file()) return;
    pipe_rec r = pipe_record(key.bytes); int fd = open(pipe_file(), O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0644); if (fd >= 0) { (void)!write(fd, &r, sizeof r); close(fd); } }
/* Make a pipeline away from the program's thread. Returns 0 when it cannot be made: the caller then tries it itself and
   says why. 2: this is the first draw that asks for it. */
static pthread_cond_t g_warm_made = PTHREAD_COND_INITIALIZER;
static int pipe_later(NSData *key, id<MTLFunction> vf, id<MTLFunction> pf, NSArray *attr) {
    static NSMutableDictionary *making;   /* pipe11 -> true while it is made, false when that failed */
    pthread_mutex_lock(&g_warm_lock); if (!making) making = [NSMutableDictionary new]; NSNumber *m = making[key]; if (!m) making[key] = @YES; int ok = !m || m.boolValue; pthread_mutex_unlock(&g_warm_lock);
    if (m) return ok;
    MTLRenderPipelineDescriptor *d = pipe_descriptor(key.bytes, vf, pf, attr);
    dispatch_async(maker(), ^{ @autoreleasepool {
        id<MTLRenderPipelineState> p = pipe_ready(key); if (!p && (p = [g_dev newRenderPipelineStateWithDescriptor:d error:nil])) pipe_remember(key, p);
        pthread_mutex_lock(&g_warm_lock); if (p) [making removeObjectForKey:key]; else making[key] = @NO; pthread_cond_broadcast(&g_warm_made); pthread_mutex_unlock(&g_warm_lock); [p release]; } });
    return 2; }
