// Direct3D 12 textures that nothing uses leave the graphics memory and come back (w64/d3d12_park.h).
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 0; }
static void unused(void) {}
void *w64_native_fn(const char *dll, const char *name) { return unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }
enum { RGBA = 28, BC1 = 71, MANY = 48 };
static t12 *list, *queue, *up, *down, *heap, *cpu; static id<MTLComputePipelineState> look; static id<MTLBuffer> seen;
static double held(void) { task_vm_info_data_t v = {0}; mach_msg_type_number_t n = TASK_VM_INFO_COUNT; task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&v, &n); return v.phys_footprint / 1048576.; }

static t12 *buffer(uint32_t kind, uint64_t n) { uint8_t d[56] = {0}; uint32_t h[5] = {kind}; d[0] = 1; memcpy(d + 16, &n, 8); d[24] = d[28] = d[30] = d[36] = d[44] = 1; t12 *o = 0; assert(!w_ID3D12Device_CreateCommittedResource(0, h, 0, d, 0, 0, 0, &o)); return o; }
static t12 *texture(uint32_t dim, uint32_t w, uint32_t h, uint16_t dz, uint16_t mips, uint32_t fmt, uint32_t flags) { uint8_t d[56] = {0}; uint32_t p[5] = {1}, f[] = {fmt, 1}; uint64_t W = w; d[0] = dim; memcpy(d + 16, &W, 8); memcpy(d + 24, &h, 4); memcpy(d + 28, &dz, 2); memcpy(d + 30, &mips, 2); memcpy(d + 32, f, 8); memcpy(d + 48, &flags, 4); t12 *o = 0; assert(!w_ID3D12Device_CreateCommittedResource(0, p, 0, d, 0, 0, 0, &o)); return o; }
static uint32_t word(uint32_t seed, uint64_t i) { uint32_t x = seed * 2654435761u + (uint32_t)i * 2246822519u; return x ^ x >> 15; }
static void begin(void) { w_ID3D12GraphicsCommandList_Reset(list, 0, 0); }
static void run(void) { w_ID3D12GraphicsCommandList_Close(list); id<MTLCommandBuffer> c = [list->cb retain]; w_ID3D12CommandQueue_ExecuteCommandLists(queue, 1, &list); [c waitUntilCompleted]; assert(c.status == MTLCommandBufferStatusCompleted); [c release]; }
/* every level goes in, and out again, through the program's own calls */
static void copy_all(t12 *t, t12 *b, int in) { uint64_t at = 0; uint32_t subs = t->tex.mipmapLevelCount * t->tex.arrayLength; for (uint32_t s = 0; s < subs; s++) { uint64_t lay[4], n; w_ID3D12Device_GetCopyableFootprints(0, t->desc, s, 1, 0, lay, 0, 0, &n);
    uint8_t T[48] = {0}, B[48] = {0}; memcpy(T, &t, 8); memcpy(T + 16, &s, 4); memcpy(B, &b, 8); B[8] = 1; memcpy(B + 16, lay, 32); memcpy(B + 16, &at, 8); w_ID3D12GraphicsCommandList_CopyTextureRegion(list, in ? T : B, 0, 0, 0, in ? B : T, 0); at += (n + 511) & ~511ull; } assert(at <= b->buf.length); }
static uint64_t each_word(t12 *t, uint32_t seed, void (^f)(uint32_t *p, uint32_t v), uint8_t *base) { uint64_t at = 0; uint32_t subs = t->tex.mipmapLevelCount * t->tex.arrayLength; for (uint32_t s = 0; s < subs; s++) { uint64_t lay[4], n, line; uint32_t rows; w_ID3D12Device_GetCopyableFootprints(0, t->desc, s, 1, 0, lay, &rows, &line, &n); uint32_t *L = (uint32_t *)(lay + 1);
    for (uint32_t z = 0; z < L[3]; z++) for (uint32_t r = 0; r < rows; r++) for (uint32_t x = 0; x < line / 4; x++) f((uint32_t *)(base + at + ((uint64_t)z * rows + r) * L[4]) + x, word(seed + s, ((uint64_t)z * rows + r) * 65536 + x)); at += (n + 511) & ~511ull; } return at; }
static void fill(t12 *t, uint32_t seed) { each_word(t, seed, ^(uint32_t *p, uint32_t v) { *p = v; }, up->buf.contents); begin(); copy_all(t, up, 1);
    /* the log says how much of a frame went into uploads: only what comes out of upload memory counts, when the list is handed over */
    uint32_t n = g_did.uploads; uint64_t b = g_did.bytes; assert(list->L->nup == (up->heap == 2 ? t->tex.mipmapLevelCount * t->tex.arrayLength : 0) && (up->heap != 2 || list->L->upb)); uint32_t nup = list->L->nup; uint64_t upb = list->L->upb;
    run(); assert(g_did.uploads == n + nup && g_did.bytes == b + upb); }
static void check(t12 *t, uint32_t seed) { memset(down->buf.contents, 0, down->buf.length); begin(); copy_all(t, down, 0); assert(!list->L->nup); run(); __block int bad = 0; each_word(t, seed, ^(uint32_t *p, uint32_t v) { bad += *p != v; }, down->buf.contents); assert(!bad); }
/* what a shader finds behind the table: slot i of the heap the GPU sees */
static uint32_t shader(uint32_t i) { begin(); id<MTLComputeCommandEncoder> e = [list->cb computeCommandEncoder]; [e setComputePipelineState:look]; [e setBuffer:heap->buf offset:24 * i atIndex:0]; [e setBuffer:seen offset:0 atIndex:1]; [e dispatchThreads:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)]; [e endEncoding]; run(); return *(uint32_t *)seen.contents; }
static void look_at(t12 *t, uint32_t i) { w_ID3D12Device_CreateShaderResourceView(0, t, 0, cpu->slots + i); }
static void show(uint32_t to, uint32_t from) { w_ID3D12Device_CopyDescriptorsSimple(0, 1, heap->slots + to, cpu->slots + from, 0); }
/* frames, until nothing more leaves */
static void frames(double s) { double t = CACurrentMediaTime(); while (CACurrentMediaTime() - t < s) @autoreleasepool { begin(); run(); exhume(); park12(); usleep(4000); } }
static int away(t12 *t) { return t->pk && pk(t->pk)->st == AWAY; }

int main(void) { @autoreleasepool {
    init(); if (!g_dev) { puts("no GPU"); return 0; } setenv("W64_PARK_TEXTURES", "1", 1); setenv("W64_PARK_AFTER", "1", 1); init12();
    uint32_t qd[4] = {0}, hd[4] = {0, 256, 1}, cd[4] = {0, 256, 0}; w_ID3D12Device_CreateCommandQueue(0, qd, 0, &queue); w_ID3D12Device_CreateCommandList(0, 0, 0, 0, 0, 0, &list); w_ID3D12Device_CreateDescriptorHeap(0, hd, 0, &heap); w_ID3D12Device_CreateDescriptorHeap(0, cd, 0, &cpu);
    up = buffer(2, 24 << 20); down = buffer(3, 24 << 20); seen = [g_dev newBufferWithLength:16 options:0]; NSError *er = nil;
    id<MTLLibrary> l = [g_dev newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal; struct S { ulong a; texture2d<float> t; ulong c; }; kernel void look(device S &s [[buffer(0)]], device uint &o [[buffer(1)]]) { o = pack_float_to_unorm4x8(s.t.read(uint2(3, 0), 0)); }" options:nil error:&er]; if (!l) NSLog(@"%@", er); look = [g_dev newComputePipelineStateWithFunction:[l newFunctionWithName:@"look"] error:&er]; assert(look);

    /* which ones may leave at all */
    t12 *target = texture(3, 512, 512, 1, 1, RGBA, 1), *written = texture(3, 512, 512, 1, 1, RGBA, 4), *little = texture(3, 64, 64, 1, 1, RGBA, 0); t12 *depth = texture(3, 512, 512, 1, 1, 40, 2); assert(target->pk && written->pk && !depth->pk && !little->pk);

    t12 *t[MANY]; for (int i = 0; i < MANY; i++) { t[i] = texture(3, 1024, 1024, 1, 11, RGBA, 0); assert(t[i]->pk); fill(t[i], 100 * i); look_at(t[i], i); }
    t12 *odd[3] = {texture(3, 1020, 516, 3, 9, BC1, 0), texture(4, 100, 60, 40, 6, RGBA, 0), texture(3, 333, 1001, 2, 1, RGBA, 0)}; for (int i = 0; i < 3; i++) { assert(odd[i]->pk); fill(odd[i], 7000 + 100 * i); }
    show(5, 5); show(6, 6); double full = held(); MTLResourceID was = t[9]->tex.gpuResourceID; frames(4);
    /* everything left but what the GPU's table names */
    for (int i = 0; i < MANY; i++) assert(away(t[i]) == (i != 5 && i != 6)); for (int i = 0; i < 3; i++) assert(away(odd[i])); double now = held(); fprintf(stderr, "all here %.0f MB, unused ones away %.0f MB\n", full, now); assert(full - now > 5.3 * (MANY - 2) * .85); puts("leave ok");

    /* a shader finds each as it was, through a table written just before, and Metal's number for it is the old one */
    for (int i = 0; i < MANY; i += 3) { show(20, i); assert(!away(t[i])); assert(shader(20) == word(100 * i, 3)); } MTLResourceID is = t[9]->tex.gpuResourceID; assert(!memcmp(&was, &is, 8)); assert(shader(5) == word(500, 3)); puts("draw ok");
    for (int i = 0; i < MANY; i++) check(t[i], 100 * i); for (int i = 0; i < 3; i++) check(odd[i], 7000 + 100 * i); puts("copy ok");

    /* part of one that is away is written: the rest is as it was. A list that waits to be run keeps what it copies here. */
    frames(4); assert(away(t[1]) && away(t[2])); t12 *half = texture(3, 512, 512, 1, 1, RGBA, 0); fill(half, 9000); begin(); { uint8_t D[48] = {0}, S[48] = {0}; memcpy(D, &t[1], 8); D[16] = 1; memcpy(S, &half, 8); w_ID3D12GraphicsCommandList_CopyTextureRegion(list, D, 0, 0, 0, S, 0); }
    assert(!away(t[1])); double w = CACurrentMediaTime(); while (CACurrentMediaTime() - w < 3) @autoreleasepool { exhume(); park12(); usleep(4000); } assert(!away(t[1]) && !away(half)); run();
    memset(down->buf.contents, 0, down->buf.length); begin(); copy_all(t[1], down, 0); run(); __block int bad = 0; __block uint64_t k = 0; each_word(t[1], 100, ^(uint32_t *p, uint32_t v) { uint64_t j = k++; if (j >= 1024 * 1024 && j < 1024 * 1024 + 512 * 512) { uint64_t q = j - 1024 * 1024; v = word(9000, q / 512 * 65536 + q % 512); } bad += *p != v; }, down->buf.contents); assert(!bad);
    puts("write ok");

    /* destroyed while away, on its way, and while a table still names it; its number is not given out until the table lets go */
    frames(4); assert(away(t[10])); t_release(t[10]); t[10] = 0; uint32_t n = t[5]->pk; assert(pk(n)->used == 1); t_release(t[5]); t[5] = 0; t12 *more[8]; for (int i = 0; i < 8; i++) { more[i] = texture(3, 512, 512, 1, 1, RGBA, 0); assert(more[i]->pk && more[i]->pk != n); } show(5, 6); assert(!pk(n)->used);
    assert(pk(t[6]->pk)->used == 2); for (int i = 0; i < 8; i++) t_release(more[i]); t_release(heap); assert(!pk(t[6]->pk)->used); w_ID3D12Device_CreateDescriptorHeap(0, hd, 0, &heap); puts("destroy ok");

    /* threads that write tables while frames go by: whatever a table names is here, and right */
    __block _Atomic int stop = 0, wakes = 0; t12 **T = t; dispatch_group_t g = dispatch_group_create(); for (int k = 0; k < 4; k++) dispatch_group_async(g, dispatch_get_global_queue(0, 0), ^{ uint32_t s = k + 1; while (!stop) { s = s * 1103515245 + 12345; int i = (s >> 16) % MANY, at = 30 + 50 * k + (s >> 8) % 4; if (!T[i]) continue; if (away(T[i])) wakes++; show(at, i); assert(pk(T[i]->pk)->used && !away(T[i])); usleep(200000); } });
    double z = CACurrentMediaTime(); uint32_t i = 0; while (CACurrentMediaTime() - z < 8) @autoreleasepool { i = (i + 1) % MANY; if (t[i]) { show(20, i); assert(shader(20) == word(100 * i, 3)); } exhume(); park12(); usleep(30000); } stop = 1; dispatch_group_wait(g, DISPATCH_TIME_FOREVER);
    for (int i = 0; i < MANY; i++) if (t[i] && i != 1) check(t[i], 100 * i); fprintf(stderr, "%d came back for the threads, %u in all\n", wakes, g_nwoken); puts("threads ok");

    /* one that the program draws into: what it drew is there when it comes back, for a shader and for the next list that draws into it. One that a list will draw into stays */
    { t12 *rh = 0; uint32_t rd[4] = {2, 4, 0}; w_ID3D12Device_CreateDescriptorHeap(0, rd, 0, &rh); slot *at = rh->slots; float c[4] = {1, 0, 1, 0}; w_ID3D12Device_CreateRenderTargetView(0, target, 0, at); begin(); w_ID3D12GraphicsCommandList_ClearRenderTargetView(list, at, c, 0, 0); run();
      for (int i = 0; i < 400 && pk(target->pk)->used; i++) usleep(1000); assert(!pk(target->pk)->used); frames(4); assert(away(target) && away(written)); look_at(target, 60); show(20, 60); assert(!away(target) && shader(20) == 0x00ff00ff);
      show(20, 6); frames(4); assert(away(target)); begin(); w_ID3D12GraphicsCommandList_OMSetRenderTargets(list, 1, &at, 0, 0); assert(!away(target)); double w = CACurrentMediaTime(); while (CACurrentMediaTime() - w < 3) @autoreleasepool { exhume(); park12(); usleep(4000); } assert(!away(target)); run(); show(20, 60); assert(shader(20) == 0x00ff00ff); show(20, 6);
      /* one that shaders only write, through a table */
      w_ID3D12Device_CreateUnorderedAccessView(0, written, 0, 0, cpu->slots + 61); show(21, 61); assert(!away(written) && pk(written->pk)->used == 1); frames(4); assert(!away(written)); show(21, 6); assert(!pk(written->pk)->used); show(20, 60); show(20, 6); puts("drawn ok"); }

    /* while a game loads, without a frame: what only copies touched leaves as others are made, and keeps what it holds. Not what was drawn into, and not what nothing has filled */
    { t12 *m[24], *none = texture(3, 1024, 1024, 1, 1, RGBA, 0); for (int i = 0; i < 24; i++) { m[i] = texture(3, 1024, 1024, 1, 1, RGBA, 0); fill(m[i], 40 * i); } double w = CACurrentMediaTime(); int n = 0; while (n < 24 && CACurrentMediaTime() - w < 3) { usleep(20000); t_release(texture(3, 64, 64, 1, 1, RGBA, 0)); n = 0; for (int i = 0; i < 24; i++) n += away(m[i]); }
      fprintf(stderr, "24 left %.2f s after the last was filled\n", CACurrentMediaTime() - w); assert(n == 24 && !away(none) && !away(target)); for (int i = 0; i < 24; i++) check(m[i], 40 * i); puts("load ok"); }

    /* one texture comes back from a place while the next one is put there, in two jobs with a map each. Without the fence some 5 of 100 came back wrong */
    { enum { SIDE = 2048, BYTES = SIDE * SIDE * 4 }; MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:SIDE height:SIDE mipmapped:NO]; d.storageMode = MTLStorageModePrivate; id<MTLTexture> home = [g_dev newTextureWithDescriptor:d], next = [g_dev newTextureWithDescriptor:d]; MTLSize sz = MTLSizeMake(SIDE, SIDE, 1); MTLOrigin z = MTLOriginMake(0, 0, 0);
      id<MTLBuffer> in = [g_dev newBufferWithLength:BYTES options:0], out = [g_dev newBufferWithLength:BYTES options:0]; memset(in.contents, 0x22, BYTES); struct shelf *sh = 0; uint32_t at = 0; if (!find_place(BYTES, 0, &sh, &at)) { add_shelf(BYTES); assert(find_place(BYTES, 0, &sh, &at)); }
      void (^job)(id<MTLBuffer>, id<MTLTexture>, int, int) = ^(id<MTLBuffer> b, id<MTLTexture> t, int back, int shelf) { id<MTLCommandBuffer> c = [g_q commandBuffer]; id<MTLBlitCommandEncoder> e = shelf ? shelf_pass(c) : [c blitCommandEncoder]; if (back) [e copyFromBuffer:b sourceOffset:0 sourceBytesPerRow:SIDE * 4 sourceBytesPerImage:BYTES sourceSize:sz toTexture:t destinationSlice:0 destinationLevel:0 destinationOrigin:z]; else [e copyFromTexture:t sourceSlice:0 sourceLevel:0 sourceOrigin:z sourceSize:sz toBuffer:b destinationOffset:0 destinationBytesPerRow:SIDE * 4 destinationBytesPerImage:BYTES]; if (shelf) shelf_done(e); else [e endEncoding]; [c commit]; if (!shelf || !back) [c waitUntilCompleted]; };
      job(in, next, 1, 0); int wrong = 0; for (int r = 0; r < 200; r++) @autoreleasepool { id<MTLBuffer> one = shelf_part(sh, at, BYTES), two = shelf_part(sh, at, BYTES); memset(one.contents, 0x11, BYTES); job(one, home, 1, 1); job(two, next, 0, 1); job(out, home, 0, 0); uint32_t *u = out.contents; for (int i = 0; i < BYTES / 4; i++) if (u[i] != 0x11111111) { wrong++; break; } }
      assert(!wrong); give_place(sh, at, BYTES); [home release]; [next release]; [in release]; [out release]; puts("places ok"); }

    /* a list that is recorded anew without having run, or destroyed, lets go of what it copies. Last, since Metal's validation counts such a texture as in use for good */
    uint32_t u2 = pk(t[2]->pk)->used, u3 = pk(t[3]->pk)->used; begin(); copy_all(t[2], down, 0); t12 *l2 = 0; begin(); w_ID3D12Device_CreateCommandList(0, 0, 0, 0, 0, 0, &l2); w_ID3D12GraphicsCommandList_Reset(l2, 0, 0); { t12 *s = list; list = l2; copy_all(t[3], down, 0); list = s; } t_release(l2); assert(pk(t[2]->pk)->used == u2 && pk(t[3]->pk)->used == u3); run(); puts("lists ok");

    /* what the counting costs a program that writes tables all the time */
    uint64_t q = clock_gettime_nsec_np(CLOCK_UPTIME_RAW); for (int r = 0; r < 200000; r++) w_ID3D12Device_CopyDescriptorsSimple(0, 16, heap->slots + 16 * (r % 8), cpu->slots + 16 * ((r >> 3) % 3), 0); fprintf(stderr, "%.1f ns for a descriptor\n", (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - q) / 3.2e6);
    puts("speed ok"); return 0; } }
