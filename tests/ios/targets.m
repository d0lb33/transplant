// A clear stays with its targets and inside its viewport, and a target without alpha has none to lose.
#define DAISY_IOS_D3D9 1
#include "../../runtime/d3d9_device.m"
#undef NDEBUG
#include <assert.h>
#include <sys/mman.h>

const char *pe2_root;
uint8_t *pe2_mem;
uint32_t pe2_d3d9_obj; uint64_t pe2_img_lo, pe2_img_hi;
uint32_t pe2_native_addr(const char *dll, const char *name) { return 4; }
void pe2_window_size(gp h, int *w, int *hh) { *w = *hh = 64; }
void pe2_set_mode(gp h, int w, int hh) {}

#define DEVICE(m, ...) assert(!n_IDirect3DDevice9_##m((uint32_t[10]){d->obj, __VA_ARGS__}))
enum { N = 64, COLOR = 1, DEPTH = 2, STENCIL = 4 };
static uint32_t *mem;
static device *d;

static uint32_t color(uint32_t fmt) { DEVICE(CreateRenderTarget, N, N, fmt, 0, 0, 0, A32(mem), 0); return mem[0]; }
static uint32_t depth(uint32_t fmt, int n) { DEVICE(CreateDepthStencilSurface, n, n, fmt, 0, 0, 0, A32(mem), 0); return mem[0]; }
static void view(int x, int y, int w, int h) { uint32_t v[] = {x, y, w, h, 0, u_of(1)}; memcpy(mem, v, sizeof v); DEVICE(SetViewport, A32(mem)); }
static void clear(int what, uint32_t c, float z, uint32_t s) { DEVICE(Clear, 0, 0, what, c, u_of(z), s); }
static uint32_t read_(id<MTLTexture> t, int x, int y, MTLBlitOption part) {       /* what the GPU has */
    id<MTLBuffer> b = [d->dev newBufferWithLength:4 options:MTLResourceStorageModeShared];
    enc_end(d); cmd_begin(d);
    id<MTLBlitCommandEncoder> e = [d->cmd blitCommandEncoder];
    [e copyFromTexture:t sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(x, y, 0) sourceSize:MTLSizeMake(1, 1, 1)
              toBuffer:b destinationOffset:0 destinationBytesPerRow:256 destinationBytesPerImage:256 options:part];
    [e endEncoding]; cmd_commit(d, 1); cmd_begin(d);
    uint32_t v = *(uint32_t *)b.contents; [b release]; return v;
}
static uint32_t at(uint32_t s, int x, int y) { return read_(R(s)->parent->tex, x, y, 0); }
static float z_at(uint32_t s, int x, int y) { return f_of(read_(R(s)->parent->tex, x, y, MTLBlitOptionDepthFromDepthStencil)); }
static uint32_t s_at(uint32_t s, int x, int y) { return read_(R(s)->parent->tex, x, y, MTLBlitOptionStencilFromDepthStencil) & 0xff; }

static void each_clear_on_its_target(void) {
    uint32_t a = color(21), b = color(21), c = color(21), za = depth(75, N), zb = depth(75, N);
    DEVICE(SetDepthStencilSurface, za); DEVICE(SetRenderTarget, 0, a); clear(COLOR | DEPTH | STENCIL, 0x11223344, .25f, 7);
    DEVICE(SetRenderTarget, 0, b); clear(COLOR, 0x55667788, 0, 0);
    DEVICE(SetDepthStencilSurface, zb); clear(DEPTH, 0, .5f, 0);
    DEVICE(SetRenderTarget, 1, c); begin_pass(d);
    assert(at(a, 5, 5) == 0x11223344 && at(b, 5, 5) == 0x55667788 && at(c, 5, 5) == 0xff000000);
    assert(z_at(za, 5, 5) == .25f && s_at(za, 5, 5) == 7 && z_at(zb, 5, 5) == .5f);
}
static void only_the_viewport(uint32_t fmt) {                       /* four shadow maps in one texture */
    DEVICE(SetRenderTarget, 1, 0);
    uint32_t a = color(21), z = depth(fmt, N); int st = fmt == 75;
    DEVICE(SetRenderTarget, 0, a); DEVICE(SetDepthStencilSurface, z); clear(DEPTH | (st ? STENCIL : 0), 0, 1, 1);
    for (int i = 0; i < 4; i++) { view(i % 2 * 32, i / 2 * 32, 32, 32); clear(DEPTH | (st && i < 2 ? STENCIL : 0), 0, i * .25f, 10 + i); }
    begin_pass(d);
    for (int i = 0; i < 4; i++) for (int e = 0; e < 32; e += 31) {
        int x = i % 2 * 32 + e, y = i / 2 * 32 + e;
        float got = fmt == 80 ? (read_(R(z)->parent->tex, x, y, 0) & 0xffff) / 65535.f : z_at(z, x, y);
        assert(fabsf(got - i * .25f) < 1e-4f && (!st || s_at(z, x, y) == (i < 2 ? 10 + i : 1)));
    }
    int32_t r[] = {4, 4, 8, 8, 60, 60, 99, 99}; view(0, 0, N, N); memcpy(mem, r, sizeof r);
    DEVICE(Clear, 2, A32(mem), DEPTH, 0, u_of(.875f), 0);
    if (st) assert(z_at(z, 7, 7) == .875f && z_at(z, 8, 8) == 0 && z_at(z, 63, 63) == .875f && z_at(z, 59, 63) == .75f && s_at(z, 7, 7) == 10);
}
static void triangle(uint32_t c) {                                  /* fixed function, over the whole target */
    // XYZRHW is in pixels. Cover even the 2048-square target in slowest_pass_first.
    static const float at_[3][2] = {{0, 0}, {4096, 0}, {0, 4096}};
    for (int i = 0; i < 3; i++) { float *v = (float *)mem + 5 * i; v[0] = at_[i][0]; v[1] = at_[i][1]; v[2] = 0; v[3] = 1; memcpy(v + 4, &c, 4); }
    DEVICE(SetFVF, 0x44); DEVICE(SetRenderState, 22, 1); DEVICE(SetRenderState, 7, 0);
    DEVICE(SetTextureStageState, 0, 5, 0);                          /* alpha from the vertex colour */
    assert(!draw_common(d, 4, 1, 0, 0, 0, 3, 0, mem, 20, 0, 0));
}
static void no_alpha_to_lose(void) {
    uint32_t with = color(21), without = color(22);
    assert(d->bb->fmt == 22);
    for (int i = 0; i < 3; i++) {
        uint32_t t = i == 0 ? with : i == 1 ? without : d->bb->obj, kept = i ? 0xff000000 : 0;
        DEVICE(SetRenderTarget, 0, t); DEVICE(SetDepthStencilSurface, 0);
        clear(COLOR, 0x00102030, 0, 0); begin_pass(d); assert(at(t, 9, 9) == (0x102030 | kept));
        view(0, 0, 16, 16); clear(COLOR, 0x00405060, 0, 0); assert(at(t, 9, 9) == (0x405060 | kept) && at(t, 20, 9) == (0x102030 | kept));
        view(0, 0, N, N); triangle(0x00708090); assert(at(t, 9, 9) == (0x708090 | kept));
        DEVICE(ColorFill, t, 0, 0x00a0b0c0); assert(at(t, 9, 9) == (0xa0b0c0 | kept));
    }
}
static void shown_whole(void) {
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:80 height:N mipmapped:NO];
    td.usage = MTLTextureUsageRenderTarget; id<MTLTexture> screen = [d->dev newTextureWithDescriptor:td];
    uint32_t a = color(21); DEVICE(SetRenderTarget, 0, a); view(0, 0, 32, N); clear(COLOR, 0x00345678, 0, 0);
    enc_end(d); assert(d9_show(d->cmd, R(a)->parent->tex, screen, N, N));
    assert(read_(screen, 3, 60, 0) == 0xff345678 && read_(screen, 40, 3, 0) == 0xff000000 && read_(screen, 70, 3, 0) == 0xff000000);
}

// The passes of one frame are timed and the longest is named first, with its size and what it drew.
static void slowest_pass_first(void) {
    char path[] = "/tmp/daisy-times-XXXXXX", said[8192] = {0}; int file = mkstemp(path), was = dup(2); unlink(path);
    if (![d->dev supportsCounterSampling:MTLCounterSamplingPointAtStageBoundary]) return;
    uint32_t big[2], small = color(21);
    for (int i = 0; i < 2; i++) { DEVICE(CreateRenderTarget, 2048, 2048, 21, 0, 0, 0, A32(mem), 0); big[i] = mem[0]; }
    assert(!g_timed && !d3d_time_draw);
    g_time_next = 1; times_start(d); assert(g_timed && d3d_time_draw && !g_time_next);
    DEVICE(SetDepthStencilSurface, 0);
    DEVICE(SetRenderTarget, 0, small); view(0, 0, N, N); triangle(0xff112233);
    DEVICE(SetRenderTarget, 0, big[0]); view(0, 0, 2048, 2048); for (int i = 0; i < 40; i++) triangle(0xff112233);
    DEVICE(SetRenderTarget, 0, small); view(0, 0, N, N); triangle(0xff112233);
    fflush(stderr); dup2(file, 2);
    enc_end(d); times_end(d); cmd_commit(d, 1); usleep(200000);
    fflush(stderr); dup2(was, 2); close(was); pread(file, said, sizeof said - 1, 0); close(file);
    assert(!g_timed && !d3d_time_draw); cmd_begin(d);
    char *first = strstr(said, "3 passes drew for"); assert(first && (first = strchr(first, '\n')));
    assert(atof(first + 7) > 0 && strstr(first, "pass 2 at") && strstr(first, "2048x2048 format 21") && strstr(first, "40 draws of"));
    assert(strstr(first, "pass 2 at") < strstr(first, "64x64"));
    if (getenv("SHOW")) fputs(said, stderr);
}

int main(void) {
    @autoreleasepool {
        pe2_mem = mmap(0, 1ull << 32, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE | MAP_NORESERVE, -1, 0); assert(pe2_mem != MAP_FAILED);
        mem = lo_alloc(256, 1);
        d = g_dev = calloc(1, sizeof *d); d->dev = MTLCreateSystemDefaultDevice(); d->q = [d->dev newCommandQueue];
        d->libs = [NSMutableDictionary new]; d->pipes = [NSMutableDictionary new]; d->dss = [NSMutableDictionary new];
        d->samplers = [NSMutableDictionary new]; d->fvfdecls = [NSMutableDictionary new];
        for (int i = 0; i < 3; i++) d->ring[i] = [d->dev newBufferWithLength:1 << 20 options:MTLResourceStorageModeShared];
        d->layer = [[CAMetalLayer layer] retain]; d->obj = LO32(com_new(com_vtable("IDirect3DDevice9", DEV_M, 119), 16));
        d->pp[0] = d->pp[1] = N; d->pp[2] = 22; d->pp[8] = 1; d->pp[9] = 1; d->pp[10] = 75;
        cmd_begin(d); make_backbuffer(d); state_defaults(d); set_default_viewport(d);
        each_clear_on_its_target(); only_the_viewport(75); only_the_viewport(80); no_alpha_to_lose(); shown_whole(); slowest_pass_first();
        puts("targets ok");
    }
    return 0;
}
