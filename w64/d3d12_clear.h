/* Two things that Direct3D 12 allows and a Metal pass does not. Part of d3d12.h.
   A clear of a part of a target. Metal clears whole targets, so a triangle is drawn in each rectangle. It is a pass of its own, after all that the list
   did before. Cleared whole, everything around the rectangle was lost: a shadow atlas kept only the last light that was drawn into it.
   A pixel shader that writes depth in a pipeline without a depth target. Direct3D ignores what it writes, but Metal refuses the pipeline. So it gets
   a format, and is drawn in a pass with a depth target that is never in memory. */
static const char g12clrsrc[] = "#include <metal_stdlib>\nusing namespace metal;\n"
    "struct V { float4 p [[position]]; }; struct C { float4 c; float d; };\n"
    "vertex V v(uint i [[vertex_id]], constant C &c [[buffer(0)]]) { return {float4(i == 2 ? 3 : -1, i == 1 ? 3 : -1, c.d, 1)}; }\n"
    "fragment float4 f(constant C &c [[buffer(0)]]) { return c.c; }\nfragment int4 i(constant C &c [[buffer(0)]]) { return int4(c.c); }\nfragment uint4 u(constant C &c [[buffer(0)]]) { return uint4(c.c); }\n"
    "fragment void z() {}\n";
static const char *part_kind(MTLPixelFormat f) { switch ((int)f) {
    case MTLPixelFormatR8Uint: case MTLPixelFormatR16Uint: case MTLPixelFormatR32Uint: case MTLPixelFormatRG8Uint: case MTLPixelFormatRG16Uint: case MTLPixelFormatRG32Uint: case MTLPixelFormatRGBA8Uint: case MTLPixelFormatRGB10A2Uint: case MTLPixelFormatRGBA16Uint: case MTLPixelFormatRGBA32Uint: return "u";
    case MTLPixelFormatR8Sint: case MTLPixelFormatR16Sint: case MTLPixelFormatR32Sint: case MTLPixelFormatRG8Sint: case MTLPixelFormatRG16Sint: case MTLPixelFormatRG32Sint: case MTLPixelFormatRGBA8Sint: case MTLPixelFormatRGBA16Sint: case MTLPixelFormatRGBA32Sint: return "i"; }
    return "f"; }
static id<MTLRenderPipelineState> part_pipe(const slot *s, int depth) {
    static pthread_mutex_t m = PTHREAD_MUTEX_INITIALIZER; static id<MTLLibrary> lib; static NSMutableDictionary *have; MTLPixelFormat pf = s->tex.pixelFormat; id k = @((uint64_t)pf << 16 | s->tex.sampleCount << 1 | !!depth);
    pthread_mutex_lock(&m); if (!have) have = [NSMutableDictionary new]; if (!lib) lib = [g_dev newLibraryWithSource:@(g12clrsrc) options:nil error:nil]; id<MTLRenderPipelineState> r = [[have[k] retain] autorelease];
    if (!r && lib) { MTLRenderPipelineDescriptor *d = [[MTLRenderPipelineDescriptor new] autorelease]; d.rasterSampleCount = s->tex.sampleCount; d.vertexFunction = [[lib newFunctionWithName:@"v"] autorelease]; const char *f = "z";
        if (depth) { d.depthAttachmentPixelFormat = pf; if (dpf(s->tex) & 2) d.stencilAttachmentPixelFormat = pf; } else { d.colorAttachments[0].pixelFormat = pf; f = part_kind(pf); }
        d.fragmentFunction = [[lib newFunctionWithName:@(f)] autorelease]; NSError *e = nil; r = [[g_dev newRenderPipelineStateWithDescriptor:d error:&e] autorelease]; if (r) have[k] = r; else once12(e.localizedDescription.UTF8String); }
    pthread_mutex_unlock(&m); return r; }
static id<MTLDepthStencilState> part_depth(int fl) { static id<MTLDepthStencilState> s[4]; static pthread_mutex_t m = PTHREAD_MUTEX_INITIALIZER; pthread_mutex_lock(&m);
    if (!s[fl]) { MTLDepthStencilDescriptor *d = [[MTLDepthStencilDescriptor new] autorelease]; d.depthCompareFunction = MTLCompareFunctionAlways; d.depthWriteEnabled = fl & 1; if (fl & 2) { MTLStencilDescriptor *q = [[MTLStencilDescriptor new] autorelease]; q.stencilCompareFunction = MTLCompareFunctionAlways; q.depthStencilPassOperation = q.depthFailureOperation = q.stencilFailureOperation = MTLStencilOperationReplace; d.frontFaceStencil = d.backFaceStencil = q; } s[fl] = [g_dev newDepthStencilStateWithDescriptor:d]; }
    id r = s[fl]; pthread_mutex_unlock(&m); return r; }
/* fl: 0 for a color target, else depth (1) and stencil (2) */
static void clear_part(t12 *l, const slot *t, const float *c, int fl, float d, uint32_t st, uint32_t n, const int32_t *r) {
    if (!t->tex || !l->cb || fl && !(fl &= dpf(t->tex))) return; copies12(l, t->res); flushclr(l); endl(l); id<MTLRenderPipelineState> ps = part_pipe(t, fl); if (!ps) return; struct { float c[4], d, pad[3]; } v = {{0}}; if (c) memcpy(v.c, c, 16); v.d = d;
    int W = mipd(t->tex.width, t->level), H = mipd(t->tex.height, t->level), many = t->count ? t->count : 1, k = qidx(l->ltype);
    for (int i = 0; i < many; i++) { slot s = *t; s.slice += i; s.count = 1; MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor]; if (fl) dattach(p, &s, 0, 0, 0); else attach12(p, 0, &s, 0);
        id<MTLRenderCommandEncoder> e = [l->cb renderCommandEncoderWithDescriptor:p]; if (g12names) e.label = @"clear a part"; [e waitForFence:g12f[k] beforeStages:MTLRenderStageVertex]; [e setRenderPipelineState:ps]; [e setVertexBytes:&v length:sizeof v atIndex:0]; if (fl) { [e setDepthStencilState:part_depth(fl)]; [e setStencilReferenceValue:st]; } else [e setFragmentBytes:&v length:sizeof v atIndex:0];
        for (uint32_t j = 0; j < n; j++) { int a = r[4 * j] > 0 ? r[4 * j] : 0, b = r[4 * j + 1] > 0 ? r[4 * j + 1] : 0, x = r[4 * j + 2] < W ? r[4 * j + 2] : W, y = r[4 * j + 3] < H ? r[4 * j + 3] : H; if (x <= a || y <= b) continue; [e setScissorRect:(MTLScissorRect){a, b, x - a, y - b}]; [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3]; }
        [e updateFence:g12f[k] afterStages:MTLRenderStageFragment]; [e endEncoding]; } }

/* Does a pixel shader write depth (1) or the stencil (2)? From the list of what it gives out. */
static int makes_depth(const uint8_t *c, uint64_t n) { int r = 0; if (!c || n < 32 || memcmp(c, "DXBC", 4)) return 0; uint32_t parts = RD32(c, 28); if (parts > 64 || 32 + 4ull * parts > n) return 0;
    for (uint32_t i = 0; i < parts; i++) { uint64_t at = RD32(c, 32 + 4 * i); if (at + 16 > n) continue; const uint8_t *p = c + at + 8; uint64_t m = RD32(p, -4), step = !memcmp(p - 8, "OSG1", 4) ? 32 : !memcmp(p - 8, "OSGN", 4) ? 24 : 0; if (!step || m < 8 || at + 8 + m > n) continue;
        uint64_t k = RD32(p, 0), q = RD32(p, 4); for (; k-- && q + step <= m; q += step) { uint32_t s = RD32(p, q + (step == 32 ? 4 : 0)); if (s >= m) continue; const char *t = (const char *)p + s; uint64_t left = m - s; if (left > 8 && !strncasecmp(t, "SV_Depth", 8)) r |= 1; if (left > 13 && !strncasecmp(t, "SV_StencilRef", 13)) r |= 2; } }
    return r; }
/* a depth target of a pass's size that has no memory */
static id<MTLTexture> no_depth(NSUInteger w, NSUInteger h, NSUInteger samples, NSUInteger layers) {
    static pthread_mutex_t m = PTHREAD_MUTEX_INITIALIZER; static NSMutableDictionary *have; id k = [NSString stringWithFormat:@"%lu %lu %lu %lu", (unsigned long)w, (unsigned long)h, (unsigned long)samples, (unsigned long)layers]; pthread_mutex_lock(&m); if (!have) have = [NSMutableDictionary new]; id<MTLTexture> t = [[have[k] retain] autorelease];
    if (!t) { MTLTextureDescriptor *d = [[MTLTextureDescriptor new] autorelease]; d.textureType = layers > 1 ? samples > 1 ? MTLTextureType2DMultisampleArray : MTLTextureType2DArray : samples > 1 ? MTLTextureType2DMultisample : MTLTextureType2D; d.pixelFormat = MTLPixelFormatDepth32Float_Stencil8; d.width = w; d.height = h; d.sampleCount = samples; d.arrayLength = layers > 1 ? layers : 1;
        d.storageMode = MTLStorageModeMemoryless; d.usage = MTLTextureUsageRenderTarget; t = [[g_dev newTextureWithDescriptor:d] autorelease]; if (have.count > 32) [have removeAllObjects]; if (t) have[k] = t; }
    pthread_mutex_unlock(&m); return t; }
static void attach_no_depth(MTLRenderPassDescriptor *p, NSUInteger w, NSUInteger h) { NSUInteger samples = p.defaultRasterSampleCount ? p.defaultRasterSampleCount : 1; for (int i = 0; i < 8; i++) { id<MTLTexture> t = p.colorAttachments[i].texture; if (!t) continue; w = mipd(t.width, p.colorAttachments[i].level), h = mipd(t.height, p.colorAttachments[i].level); samples = t.sampleCount; break; }
    id<MTLTexture> t = no_depth(w, h, samples, p.renderTargetArrayLength); MTLRenderPassDepthAttachmentDescriptor *a = p.depthAttachment; a.texture = t; a.loadAction = MTLLoadActionClear; a.clearDepth = 1; a.storeAction = MTLStoreActionDontCare; MTLRenderPassStencilAttachmentDescriptor *s = p.stencilAttachment; s.texture = t; s.loadAction = MTLLoadActionClear; s.storeAction = MTLStoreActionDontCare; }
