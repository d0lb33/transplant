/* A few frames in full, for a fault that comes and goes (docs/IOS.md, Recording frames). A file "record" in the log folder, with a number of
   frames in it, starts one while the program runs. "Recording" beside it then has draws.txt: every draw with what it was given, and the content
   of its constants and of the start of its vertices as a hash. data.bin has a small picture of each target after each pass, and those constants.
   tools/record_frames.py asks for one and compares its frames. Costs one test per draw when nothing is recorded. */
static int g_rec, g_recn; static FILE *g_rect, *g_recd; static NSString *g_recdir; static uint64_t g_recat;
static NSMutableArray *g_recbuf, *g_recnote; static NSMutableSet *g_recseen; static id<MTLComputePipelineState> g_recp; static id<MTLTexture> g_rectex[9];
static uint64_t rec_hash(const void *p, size_t n) { uint64_t h = 14695981039346656037ull; const uint8_t *b = p; for (; n >= 8; n -= 8, b += 8) { uint64_t v; memcpy(&v, b, 8); h = (h ^ v) * 1099511628211ull; h ^= h >> 29; } while (n--) h = (h ^ *b++) * 1099511628211ull; return h; }
static int rec_whole(MTLPixelFormat f) { static const uint8_t l[] = {13, 14, 23, 24, 33, 34, 53, 54, 63, 64, 73, 74, 91, 103, 104, 113, 114, 123, 124}; for (unsigned i = 0; i < sizeof l; i++) if (f == l[i]) return 1; return f == MTLPixelFormatStencil8; }
/* a picture of t, wide pixels across at most, after what the open command buffer has so far; no encoder is open */
static void rec_picture(const char *what, int slot, id<MTLTexture> t, uint32_t wide) {
    if (!t || t.textureType != MTLTextureType2D || !(t.usage & MTLTextureUsageShaderRead) || rec_whole(t.pixelFormat) || !g_recp) return;
    uint32_t w = MIN((uint32_t)t.width, wide), h = MAX(1u, (uint32_t)(t.height * w / t.width)), s[4] = {w, h, (uint32_t)t.width, (uint32_t)t.height};
    id<MTLBuffer> b = [g_dev newBufferWithLength:(NSUInteger)w * h * 8 options:MTLResourceStorageModeShared]; if (!b) return;
    id<MTLComputeCommandEncoder> e = [cb() computeCommandEncoder]; [e setComputePipelineState:g_recp]; [e setTexture:t atIndex:0]; [e setBuffer:b offset:0 atIndex:0]; [e setBytes:s length:sizeof s atIndex:1];
    [e dispatchThreads:MTLSizeMake(w, h, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)]; [e endEncoding]; [g_recbuf addObject:b]; [b release];
    [g_recnote addObject:[NSString stringWithFormat:@"p %d %s %d %u %u %lu %u %u", g_recn, what, slot, w, h, (unsigned long)t.pixelFormat, s[2], s[3]]]; }
static void rec_open(void) { for (int i = 0; i < 9; i++) { obj *v = i < 8 ? C.rtv[i] : C.dsv; [g_rectex[i] release]; g_rectex[i] = v ? [v->tex retain] : nil; } fprintf(g_rect, "pass %u\n", g_passn); }
static void rec_close(void) { char n[16]; snprintf(n, sizeof n, "%u", g_passn); for (int i = 0; i < 9; i++) if (g_rectex[i]) { rec_picture(n, i, g_rectex[i], 160); [g_rectex[i] release]; g_rectex[i] = nil; } }
/* Constants must stay as they are until the GPU is done with the draw. Each one is looked at again when its job ends, before its buffer can be
   used again; "late" in draws.txt names those that changed. */
static NSMutableArray *g_reckept, *g_reclate; static pthread_mutex_t g_reclock = PTHREAD_MUTEX_INITIALIZER;
static void rec_keep(int s, int slot, obj *o, NSUInteger at, NSUInteger n, uint64_t h) { if (!g_reckept) g_reckept = [NSMutableArray new]; [g_reckept addObject:@[o->buf, @(at), @(n), @(h), [NSData dataWithBytes:(char *)o->buf.contents + at length:n], [NSString stringWithFormat:@"frame %d pass %u %s c%d=%llu", g_recn, g_passn, C.s[s].sh->name, slot, o->id]]]; }
static void rec_late(id<MTLCommandBuffer> c) { if (!g_reckept.count) return; NSArray *k = g_reckept; g_reckept = nil; if (!g_reclate) g_reclate = [NSMutableArray new];
    [c addCompletedHandler:^(id<MTLCommandBuffer> b) { @autoreleasepool { for (NSArray *e in k) { const char *p = (char *)[(id<MTLBuffer>)e[0] contents] + [e[1] unsignedLongValue]; NSUInteger n = [e[2] unsignedLongValue], i = 0; const char *q = [(NSData *)e[4] bytes]; if (!memcmp(p, q, n)) continue;
        while (p[i] == q[i]) i++; i &= ~(NSUInteger)3; float was = 0, is = 0; if (i + 4 <= n) memcpy(&was, q + i, 4), memcpy(&is, p + i, 4);
        pthread_mutex_lock(&g_reclock); [g_reclate addObject:[NSString stringWithFormat:@"late %@ from byte %lu of %lu: %g, was %g", e[5], (unsigned long)i, (unsigned long)n, is, was]]; pthread_mutex_unlock(&g_reclock); } [k release]; } }]; }
/* What the buffers that shaders read held: after a pass (the GPU's copy, so what it saw) each that the pass read, once until something writes it again.
   "b" lines in draws.txt: frame, pass, buffer, its size, a hash of its start; that start once in data.bin if it is small. */
#define REC_START (4u << 20)
static NSMutableDictionary *g_recread; static NSMutableSet *g_reckeeps; static NSMutableArray *g_recheld;   /* of the open pass: id -> buffer; those copied since they were written; [line, hash, data] */
static void rec_reads(obj *o, int wrote) { if (!g_recread) { g_recread = [NSMutableDictionary new]; g_reckeeps = [NSMutableSet new]; } if (wrote) [g_reckeeps removeObject:@((uintptr_t)o->buf)]; else if (o->buf) g_recread[@(o->id)] = o->buf; }
static void rec_buffers(void) { if (!g_recread.count) return; id<MTLBlitCommandEncoder> e = nil; id<MTLCommandBuffer> c = cb(); NSMutableArray *all = [NSMutableArray array];
    for (NSNumber *k in g_recread) { id<MTLBuffer> b = g_recread[k]; NSNumber *own = @((uintptr_t)b); if ([g_reckeeps containsObject:own]) continue; [g_reckeeps addObject:own];
        NSUInteger n = MIN(b.length, REC_START) & ~3u; id<MTLBuffer> to = [g_dev newBufferWithLength:MAX(n, 4) options:MTLResourceStorageModeShared]; if (!to) continue; if (!e) e = [c blitCommandEncoder]; [e copyFromBuffer:b sourceOffset:0 toBuffer:to destinationOffset:0 size:n];
        [all addObject:@[[NSString stringWithFormat:@"b %d %u %@ %lu", g_recn, g_passn, k, (unsigned long)b.length], to]]; [to release]; }
    [e endEncoding]; [g_recread removeAllObjects]; if (!all.count) return; if (!g_recheld) g_recheld = [NSMutableArray new]; NSMutableArray *held = g_recheld;
    [c addCompletedHandler:^(id<MTLCommandBuffer> x) { @autoreleasepool { for (NSArray *a in all) { id<MTLBuffer> b = a[1]; uint64_t h = rec_hash(b.contents, b.length); NSData *d = b.length <= 1 << 18 ? [NSData dataWithBytes:b.contents length:b.length] : [NSData data]; pthread_mutex_lock(&g_reclock); [held addObject:@[a[0], @(h), d]]; pthread_mutex_unlock(&g_reclock); } } }]; }
static void rec_held(void) { NSMutableSet *put = [NSMutableSet set]; for (NSArray *a in g_recheld) { NSData *d = a[2]; fprintf(g_rect, "%s %016llx", [a[0] UTF8String], [a[1] unsignedLongLongValue]); if (d.length && ![put containsObject:a[1]]) { [put addObject:a[1]]; fprintf(g_rect, " @%llu+%lu", g_recat, (unsigned long)d.length); fwrite(d.bytes, 1, d.length, g_recd); g_recat += d.length; } fputc('\n', g_rect); } [g_recheld removeAllObjects]; [g_reckeeps removeAllObjects]; }
static void rec_stage(int s) { stage *g = &C.s[s]; if (!g->sh) return; struct binds *t = binds(g->sh); fprintf(g_rect, " %s", g->sh->name);
    for (int i = 0; i < t->n[0]; i++) { bnd *q = &t->of[0][i]; obj *o = g->cb[q->slot]; if (!o) { fprintf(g_rect, " c%d=none", q->slot); continue; } NSUInteger at = (NSUInteger)g->cbo[q->slot] * 16, n = q->unit ? q->unit : 256; if (at >= o->buf.length) continue; n = MIN(n, o->buf.length - at);
        const uint8_t *p = (const uint8_t *)o->buf.contents + at; uint64_t h = rec_hash(p, n); fprintf(g_rect, " c%d=%llu+%lu:%016llx%s", q->slot, o->id, (unsigned long)at, h, o->ref > 0 ? "" : "!"); if (E.buf[s][q->at] != o->buf || E.off[s][q->at] != at) fputs("!bound", g_rect); rec_keep(s, q->slot, o, at, n, h);
        if (![g_recseen containsObject:@(h)]) { [g_recseen addObject:@(h)]; fprintf(g_rect, "@%llu+%lu", g_recat, (unsigned long)n); fwrite(p, 1, n, g_recd); g_recat += n; } }
    for (int k = 1; k < 3; k++) for (int i = 0; i < t->n[k]; i++) { bnd *q = &t->of[k][i]; obj *o = k == 1 ? g->srv[q->slot] : (s == CS ? C.uav : C.ouav)[q->slot]; if (o && o->res->kind == K_BUF) rec_reads(o->res, k == 2); if (!o) fprintf(g_rect, " %c%d=none", "tu"[k - 1], q->slot); else fprintf(g_rect, " %c%d=%llu/%llu:%u:%ux%u%s", "tu"[k - 1], q->slot, o->res->id, o->id, o->vfmt, o->res->w ? o->res->w : o->res->size, o->res->h, o->ref > 0 ? "" : "!"); } }
/* one draw or dispatch as it goes to the GPU, or one that is left out */
static void rec_draw(const char *how, uint32_t n, uint32_t inst, uint32_t first, int32_t base, int indexed) {
    fprintf(g_rect, "%s %u %u %u %d", how, n, inst, first, base); if (how[0] == 'k') { rec_stage(CS); fputc('\n', g_rect); return; }
    fprintf(g_rect, " il=%llu topo=%u rs=%llu ds=%llu bl=%llu", C.il ? C.il->id : 0, C.topo, C.rs ? C.rs->id : 0, C.ds ? C.ds->id : 0, C.blend ? C.blend->id : 0);
    if (indexed && C.ib) fprintf(g_rect, " ib=%llu+%u", C.ib->id, C.ibo);
    for (int i = 0; i < 16; i++) if (C.vb[i]) { NSUInteger l = C.vb[i]->buf.length, at = MIN(l, (NSUInteger)C.vbo[i]); fprintf(g_rect, " v%d=%llu+%u/%u:%08x", i, C.vb[i]->id, C.vbo[i], C.vbs[i], (uint32_t)rec_hash((const uint8_t *)C.vb[i]->buf.contents + at, MIN(l - at, (NSUInteger)4096))); }
    fprintf(g_rect, " vp=%.4g,%.4g,%.4g,%.4g,%.4g,%.4g", C.vp[0][0], C.vp[0][1], C.vp[0][2], C.vp[0][3], C.vp[0][4], C.vp[0][5]); rec_stage(VS); rec_stage(PS); fputc('\n', g_rect); }
/* after the picture of a frame is done; back: that picture */
static void rec_present(id<MTLTexture> back) {
    if (g_rec) { rec_picture("shown", 0, back, 640); fprintf(g_rect, "frame %d end\n", g_recn); g_recn++; if (--g_rec) return;
        flush(1); for (NSUInteger i = 0; i < g_recbuf.count; i++) { id<MTLBuffer> b = g_recbuf[i]; fprintf(g_rect, "%s @%llu\n", [g_recnote[i] UTF8String], g_recat); fwrite(b.contents, 1, b.length, g_recd); g_recat += b.length; }
        pthread_mutex_lock(&g_reclock); rec_held(); fclose(g_recd); for (NSString *l in g_reclate) fprintf(g_rect, "%s\n", l.UTF8String); [g_reclate removeAllObjects]; pthread_mutex_unlock(&g_reclock); fputs("done\n", g_rect); fclose(g_rect); [g_recbuf release]; [g_recnote release]; [g_recseen release]; fprintf(stderr, "d3d11: %d frames recorded, %llu MB\n", g_recn, g_recat >> 20); return; }
    static uint32_t n; if (n++ % 15) return; if (!g_recdir) g_recdir = [[NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"DAISY Logs"] retain];
    const char *ask = [g_recdir stringByAppendingPathComponent:@"record"].fileSystemRepresentation; FILE *f = ask ? fopen(ask, "r") : 0; if (!f) return; int want = 0; if (fscanf(f, "%d", &want) != 1) want = 30; fclose(f); unlink(ask);
    NSString *to = [g_recdir stringByAppendingPathComponent:@"Recording"]; [NSFileManager.defaultManager createDirectoryAtPath:to withIntermediateDirectories:YES attributes:nil error:nil];
    if (!g_recp) { NSError *e = nil; id<MTLLibrary> l = [g_dev newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal; kernel void snap(texture2d<float, access::read> t [[texture(0)]], device half4 *o [[buffer(0)]], constant uint4 &s [[buffer(1)]], uint2 g [[thread_position_in_grid]]) { o[g.y * s.x + g.x] = half4(t.read((2 * g + 1) * s.zw / (2 * s.xy))); }" options:nil error:&e];
        id<MTLFunction> k = [l newFunctionWithName:@"snap"]; if (k) g_recp = [g_dev newComputePipelineStateWithFunction:k error:&e]; [k release]; [l release]; if (!g_recp) { fprintf(stderr, "d3d11: no recording: %s\n", e.localizedDescription.UTF8String); return; } }
    g_rect = fopen([to stringByAppendingPathComponent:@"draws.txt"].fileSystemRepresentation, "w"); g_recd = fopen([to stringByAppendingPathComponent:@"data.bin"].fileSystemRepresentation, "wb");
    if (!g_rect || !g_recd) { if (g_rect) fclose(g_rect); if (g_recd) fclose(g_recd); return; }
    g_recbuf = [NSMutableArray new]; g_recnote = [NSMutableArray new]; g_recseen = [NSMutableSet new]; g_recat = 0; g_recn = 0; g_rec = MIN(MAX(want, 1), 120); }
