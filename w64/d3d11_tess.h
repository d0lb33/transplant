/* Tessellated draws of the Direct3D 11 layer (w64/d3d11.m) on Metal's own tessellator. pe2mac/dxbc.py and w64/dxbc.c write the programs:
   the vertex shader and the hull shader run as compute shaders before the draw, and the domain shader is the vertex function of a patch.
     vertex shader   once for each vertex of an instance (of the buffer when that is shorter than the index list), into g_tess[CP]
     hull shader     once for each patch, reads those and writes the factors, and what the domain shader reads of its own
     domain shader   reads both by the number of its patch
   A draw whose counts are in a buffer is sized by a small compute shader first (Unity's water). The processor does not know how many instances
   it will have: room is made for twice what the buffer held before, and more is left out until the next frame. */
struct tess {      /* struct d_tess in pe2mac/dxbc.py, then the sizes of the dispatches and of the draw */
    uint32_t patches, insts, verts, n, unique, isize, first; int32_t base; uint32_t finst, nv, nh, m, nc, through, ilen, capi;
    uint64_t vb[16], ib, pad; uint32_t vlen[16], vstride[16], at[32][4]; uint32_t vg[4], hg[4], draw[4]; };
_Static_assert(offsetof(struct tess, vlen) == 208 && offsetof(struct tess, at) == 336 && offsetof(struct tess, vg) == 848, "as in the shaders");
enum { T_CP, T_OUT, T_PC, T_FAC, TESS_MOST = 128 << 20 };      /* bytes of one batch of instances */
static id<MTLBuffer> g_tess[4];
static id<MTLBuffer> tess_room(int k, NSUInteger n) { if (g_tess[k].length < n) { [g_tess[k] release]; g_tess[k] = [g_dev newBufferWithLength:(n + n / 4 + 65535) & ~(NSUInteger)65535 options:MTLResourceStorageModePrivate]; } return g_tess[k]; }
static int tess_kernel(obj *o) { if (o->cps) return 1; if (!o->fn || o->asked == 2) return 0; NSError *e = nil; o->cps = [g_dev newComputePipelineStateWithFunction:o->fn error:&e]; if (!o->cps) o->asked = 2, fprintf(stderr, "d3d11: %s: %s\n", o->name, e.localizedDescription.UTF8String); return o->cps != nil; }
static int tess_int(obj *o, NSString *k, int i) { return [o->bi[k][i] intValue]; }
/* the draw's pipeline: a domain and a pixel shader, and how the hull shader wants its patches cut */
static id<MTLRenderPipelineState> tess_pso(void) {
    static NSMutableDictionary *all; if (!all) all = [NSMutableDictionary new]; obj *hs = g_hs, *ds = g_ds, *ps = C.s[PS].sh;
    struct { uint64_t ds, ps; uint32_t part, prim; pipe11 w; } k; memset(&k, 0, sizeof k); k.ds = ID(ds); k.ps = ID(ps); k.part = tess_int(hs, @"hull", 1); k.prim = tess_int(hs, @"hull", 2);
    pipe11 *w = &k.w; w->smp = 1; w->tc = 3; w->blend = C.blend != 0; if (C.blend) memcpy(w->bl, C.blend->st, sizeof w->bl);
    for (int i = 0; i < 9; i++) { obj *v = i < 8 ? C.rtv[i] : C.dsv; if (v) w->f[i] = (uint32_t)v->tex.pixelFormat, w->smp = (uint32_t)v->tex.sampleCount; }
    NSData *key = [NSData dataWithBytes:&k length:sizeof k]; id p = all[key]; if (p) return p == NSNull.null ? nil : p;
    MTLRenderPipelineDescriptor *d = pipe_descriptor(w, ds->fn, ps ? ps->fn : nil, nil);
    d.tessellationPartitionMode = k.part == 2 ? MTLTessellationPartitionModePow2 : k.part == 3 ? MTLTessellationPartitionModeFractionalOdd : k.part == 4 ? MTLTessellationPartitionModeFractionalEven : MTLTessellationPartitionModeInteger;
    d.maxTessellationFactor = 64; d.tessellationFactorFormat = MTLTessellationFactorFormatHalf; d.tessellationControlPointIndexType = MTLTessellationControlPointIndexTypeNone; d.tessellationFactorStepFunction = MTLTessellationFactorStepFunctionPerPatch;
    d.tessellationOutputWindingOrder = k.prim == 4 ? MTLWindingClockwise : MTLWindingCounterClockwise;      /* the two count from opposite sides */
    NSError *e = nil; p = [g_dev newRenderPipelineStateWithDescriptor:d error:&e]; if (!p) fprintf(stderr, "d3d11: pipeline %s + %s: %s\n", ds->name, ps ? ps->name : "-", e.localizedDescription.UTF8String);
    all[key] = p ?: (id)NSNull.null; [p release]; return p; }
/* counts that only the GPU knows, checked against the room there is */
static id<MTLComputePipelineState> tess_counts(void) {
    static id<MTLComputePipelineState> s; if (s) return s; NSError *e = nil;
    id<MTLLibrary> l = [g_dev newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal;\n"
        "struct counts { uint patches, insts, verts, n, unique, isize, first, base, finst, nv, nh, m, nc, through, ilen, capi; };\n"
        "kernel void size(device counts &t [[buffer(0)]], device uint *g [[buffer(1)]], device const uint *a [[buffer(2)]], constant uint4 &c [[buffer(3)]]) {\n"
        "    t.patches = min(a[0] / t.n, c.y); t.insts = min(a[1], t.capi); if (!t.unique) t.verts = t.patches * t.n;\n"
        "    t.first = a[2] + c.z; t.base = c.x ? a[3] : 0; t.finst = a[c.x ? 4 : 3]; uint p = t.patches * t.insts, v = p ? t.verts * t.insts : 0;\n"
        "    g[0] = (v + 63) / 64; g[4] = (p + 63) / 64; g[1] = g[2] = g[5] = g[6] = 1; g[8] = p; g[9] = p ? 1 : 0; g[10] = g[11] = 0; }" options:nil error:&e];
    id<MTLFunction> f = [l newFunctionWithName:@"size"]; s = f ? [g_dev newComputePipelineStateWithFunction:f error:&e] : nil; [f release]; [l release]; if (!s) fprintf(stderr, "d3d11: tessellation: %s\n", e.localizedDescription.UTF8String); return s; }
/* 0: these shaders cannot be drawn this way. args: the counts are in that buffer. */
static int tess(int indexed, uint32_t n, uint32_t insts, uint32_t first, int32_t base, uint32_t finst, obj *args, uint32_t ao) {
    obj *vs0 = C.s[VS].sh, *hs = g_hs, *ds = g_ds, *ps = C.s[PS].sh; if (!vs0 || !hs || !ds || g_gs || C.topo < 33 || C.topo > 64) return 0; if (indexed && !C.ib) return 1;
    obj *vs = slice_vs(vs0, hs); need(hs); need(ds); need(ps); if (!vs || !vs->fn || !hs->fn || !ds->fn || !hs->bi[@"hull"] || (ps && !ps->fn) || !tess_kernel(vs) || !tess_kernel(hs) || (args && !tess_counts())) return 0;
    id<MTLRenderPipelineState> p = tess_pso(); if (!p) return 0; int dom = tess_int(hs, @"hull", 0), nc = tess_int(ds, @"tess", 2) < 0 ? 0 : tess_int(hs, @"hull", 5);
    struct tess t = {.n = C.topo - 32, .nv = [vs->bi[@"nv"] unsignedIntValue], .m = tess_int(hs, @"hull", 3), .nh = tess_int(hs, @"hull", 4), .nc = nc, .through = tess_int(hs, @"hull", 6), .first = first, .base = base};
    /* where each vertex input comes from; a slot with nothing in it, and what is past the end of a buffer, is zero */
    uint64_t held = ~0ull; obj *il = C.il; id<MTLBuffer> used[17]; int nu = 0;
    for (NSArray *a in vs->bi[@"attr"]) { struct element *e = 0; for (int i = 0; il && i < il->nel && !e; i++) if (!strcasecmp(il->el[i].sem, [a[0] UTF8String]) && il->el[i].idx == [a[1] unsignedIntValue]) e = &il->el[i];
        uint32_t r = [a[2] unsignedIntValue]; if (!e || e->slot > 15 || r > 31) continue; uint32_t s = e->slot; obj *b = C.vb[s]; uint32_t odd = b ? C.vbo[s] & 3 : 0;
        t.at[r][0] = s; t.at[r][1] = e->off + odd; t.at[r][2] = e->fmt; t.at[r][3] = !e->cls ? 0 : e->step ? e->step : ~0u; if (!b || C.vbo[s] >= b->size) { if (!e->cls) held = MIN(held, 1); continue; }
        if (!e->cls && C.vbs[s]) held = MIN(held, (b->size - C.vbo[s] + C.vbs[s] - 1) / C.vbs[s]); if (t.vb[s]) continue;
        t.vb[s] = b->buf.gpuAddress + C.vbo[s] - odd; t.vlen[s] = b->size - C.vbo[s] + odd; t.vstride[s] = C.vbs[s]; used[nu++] = b->buf; }
    uint32_t add = 0; if (indexed) { uint64_t at = C.ib->buf.gpuAddress + C.ibo; t.isize = C.ibf == 57 ? 2 : 4; add = (uint32_t)(at & 3) / t.isize; t.ib = at & ~3ull; t.ilen = C.ib->size > C.ibo ? (C.ib->size - C.ibo) / t.isize + add : 0; t.first += add; used[nu++] = C.ib->buf; if (!t.ilen) return 1; }
    const uint32_t *before = args ? (const uint32_t *)((const char *)args->buf.contents + ao) : 0; static uint32_t most = 16, mostn; if (before) { most = MAX(most, MIN(before[1], 1u << 20) * 2); mostn = MAX(mostn, MIN(before[0], 1u << 22)); }
    uint32_t count = !args ? n : indexed ? t.ilen : MAX(mostn, 4096); t.patches = count / t.n; if (!t.patches) return 1;
    if (indexed && t.isize == 2) held = MIN(held, 65536); t.unique = indexed && held < count && held <= 1u << 22; t.verts = t.unique ? (uint32_t)held : t.patches * t.n;
    uint32_t fs = dom == 3 ? 12 : 8; uint64_t patches = t.patches, one = 16ull * t.verts * t.nv + patches * (fs + 16 * nc + (t.through ? 0 : 16 * t.m * t.nh)); uint32_t cap = (uint32_t)MAX(1, TESS_MOST / one); if (one > 1u << 30) { static int said; if (!said++) fprintf(stderr, "d3d11: a tessellated draw of %u patches is too large\n", t.patches); return 1; }
    cap = MIN(cap, args ? most : insts); if (args && cap < most) { static int said; if (!said++) fprintf(stderr, "d3d11: a tessellated draw has room for %u instances\n", cap); }
    id<MTLBuffer> cp = tess_room(T_CP, 16ull * t.verts * t.nv * cap), out = tess_room(T_OUT, t.through ? 16 : 16 * patches * t.m * t.nh * cap), pc = tess_room(T_PC, nc ? 16 * patches * nc * cap : 16), fac = tess_room(T_FAC, patches * fs * cap);
    if (!cp || !out || !pc || !fac) return 1; g_did.draws++; if (timing) draws++; reach_(VS, vs); reach_(HS, hs); reach_(DS, ds); reach(PS);
    for (uint32_t done = 0; done < (args ? 1 : insts); done += cap) {
        t.capi = cap; t.insts = args ? 0 : MIN(cap, insts - done); t.finst = finst + done; uint32_t np = t.patches * t.insts, nv = t.verts * t.insts;
        memcpy(t.vg, (uint32_t[]){(nv + 63) / 64, 1, 1, 0}, 16); memcpy(t.hg, (uint32_t[]){(np + 63) / 64, 1, 1, 0}, 16); memcpy(t.draw, (uint32_t[]){np, 1, 0, 0}, 16); id<MTLBuffer> tb = [[g_dev newBufferWithBytes:&t length:sizeof t options:MTLResourceStorageModeShared] autorelease];
        end_enc(); id<MTLComputeCommandEncoder> e = g_ce = [[cb() computeCommandEncoder] retain]; e.label = pass_open(); memset(&E, 0, sizeof E);
        if (args) { [e setComputePipelineState:tess_counts()]; [e setBuffer:tb offset:0 atIndex:0]; [e setBuffer:tb offset:offsetof(struct tess, vg) atIndex:1]; [e setBuffer:args->buf offset:ao atIndex:2]; [e setBytes:(uint32_t[]){indexed, t.patches, add, 0} length:16 atIndex:3]; [e dispatchThreads:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
            end_enc(); e = g_ce = [[cb() computeCommandEncoder] retain]; e.label = pass_open(); memset(&E, 0, sizeof E); }      /* a dispatch reads its size when its encoder begins */
        for (int i = 0; i < nu; i++) [e useResource:used[i] usage:MTLResourceUsageRead];
        [e setComputePipelineState:vs->cps]; pass_draws(vs, hs); bindshader(VS, vs, CS, e); usebuf(CS, e, tb, 0, tess_int(vs, @"tess", 0)); usebuf(CS, e, cp, 0, tess_int(vs, @"tess", 1));
        [e dispatchThreadgroupsWithIndirectBuffer:tb indirectBufferOffset:offsetof(struct tess, vg) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
        [e setComputePipelineState:hs->cps]; bindshader(HS, hs, CS, e); id<MTLBuffer> to[5] = {tb, cp, out, pc, fac}; for (int i = 0; i < 5; i++) usebuf(CS, e, to[i], 0, tess_int(hs, @"tess", i));
        [e dispatchThreadgroupsWithIndirectBuffer:tb indirectBufferOffset:offsetof(struct tess, hg) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)]; end_enc();
        id<MTLRenderCommandEncoder> r = renc(); if (!r) return 1; [r setRenderPipelineState:E.pso = p]; pass_draws(ds, ps); if (!d11state(r)) return 1; if (g_rec) rec_draw("d", n, insts, first, base, indexed);
        if (indexed) [r useResource:C.ib->buf usage:MTLResourceUsageRead stages:MTLRenderStageVertex];
        bindshader(DS, ds, VS, r); bindstage(PS, r); usebuf(VS, r, tb, 0, tess_int(ds, @"tess", 0)); usebuf(VS, r, t.through ? cp : out, 0, tess_int(ds, @"tess", 1)); if (nc) usebuf(VS, r, pc, 0, tess_int(ds, @"tess", 2));
        [r setTessellationFactorBuffer:fac offset:0 instanceStride:0]; [r drawPatches:tess_int(hs, @"hull", 3) patchIndexBuffer:nil patchIndexBufferOffset:0 indirectBuffer:tb indirectBufferOffset:offsetof(struct tess, draw)]; }
    return 1; }
