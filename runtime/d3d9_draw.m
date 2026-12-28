/* D3D9 draws on Metal: pipeline objects built from the D3D state (vertex declaration, shaders or fixed function,
 * blend, targets), depth-stencil and sampler state caches, constant upload and the draw calls themselves. */
#include "d3d9_priv.h"
#include "small_formats.h"
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <pthread.h>

/* layout must match `struct Drv` in the generated MSL (d3d9_shader.c / d3d9_ff.c) */
typedef struct { float pixofs[4], fogcolor[4], fogparams[4], alphatest[4], clip[6][4]; uint32_t misc[4]; float lodbias[4][4]; float bumpmat[16][4]; float ffmisc[4]; } drv_t;

static id<MTLTexture> g_dummy[5];        /* by kind: 2 = 2D, 3 = cube, 4 = 3D; 1 = depth */
static id<MTLTexture> g_white;           /* a fixed-function stage with no texture: its texture argument is opaque white,
                                            so default stage states draw the vertex colour (as Windows does) */
static id<MTLSamplerState> g_cmp_sampler;
static void make_dummies(device *d) {
    if (g_dummy[2]) return;
    uint32_t px = 0xff000000u;           /* unbound textures read as (0, 0, 0, 1) */
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:1 height:1 mipmapped:NO];
    g_dummy[2] = [d->dev newTextureWithDescriptor:td];
    [g_dummy[2] replaceRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0 withBytes:&px bytesPerRow:4];
    { uint32_t w = 0xffffffffu; g_white = [d->dev newTextureWithDescriptor:td]; [g_white replaceRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0 withBytes:&w bytesPerRow:4]; }
    td = [MTLTextureDescriptor textureCubeDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm size:1 mipmapped:NO];
    g_dummy[3] = [d->dev newTextureWithDescriptor:td];
    for (int f = 0; f < 6; f++) [g_dummy[3] replaceRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0 slice:f withBytes:&px bytesPerRow:4 bytesPerImage:4];
    td = [MTLTextureDescriptor new]; td.textureType = MTLTextureType3D; td.pixelFormat = MTLPixelFormatBGRA8Unorm; td.width = td.height = td.depth = 1;
    g_dummy[4] = [d->dev newTextureWithDescriptor:td]; [td release];
    [g_dummy[4] replaceRegion:MTLRegionMake3D(0, 0, 0, 1, 1, 1) mipmapLevel:0 slice:0 withBytes:&px bytesPerRow:4 bytesPerImage:4];
    td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Float width:1 height:1 mipmapped:NO];
    g_dummy[1] = [d->dev newTextureWithDescriptor:td];
    float one = 1.0f; [g_dummy[1] replaceRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0 withBytes:&one bytesPerRow:4];
    MTLSamplerDescriptor *sd = [MTLSamplerDescriptor new];
    sd.minFilter = sd.magFilter = MTLSamplerMinMagFilterLinear; sd.compareFunction = MTLCompareFunctionLessEqual;
    sd.sAddressMode = sd.tAddressMode = MTLSamplerAddressModeClampToEdge;
    g_cmp_sampler = [d->dev newSamplerStateWithDescriptor:sd]; [sd release];
}

/* ---------------- vertex declarations ---------------- */
typedef struct { uint16_t stream, offset; uint8_t type, method, usage, index; } elem;
static int fvf_decl(uint32_t fvf, elem *e) {
    int n = 0; uint16_t off = 0;
    uint32_t pos = fvf & 0x400e;
    if (pos == 4) { e[n++] = (elem){0, off, 3, 0, 9, 0}; off += 16; }
    else if (pos) {
        e[n++] = (elem){0, off, 2, 0, 0, 0}; off += 12;
        int nb = pos >= 6 && pos <= 0xe ? (pos - 4) / 2 : 0;   /* XYZB1..5 */
        if (nb) { e[n++] = (elem){0, off, (uint8_t)(nb - 1 > 3 ? 3 : nb - 1), 0, 1, 0}; off += 4 * nb; }
        if (pos == 0x4002) { e[n++] = (elem){0, off, 2, 0, 3, 0}; off += 4; }   /* XYZW */
    }
    if (fvf & 0x10) { e[n++] = (elem){0, off, 2, 0, 3, 0}; off += 12; }
    if (fvf & 0x20) { e[n++] = (elem){0, off, 0, 0, 4, 0}; off += 4; }
    if (fvf & 0x40) { e[n++] = (elem){0, off, 4, 0, 10, 0}; off += 4; }
    if (fvf & 0x80) { e[n++] = (elem){0, off, 4, 0, 10, 1}; off += 4; }
    int nt = (fvf >> 8) & 0xf;
    for (int i = 0; i < nt && i < 8; i++) {
        int f = (fvf >> (16 + 2 * i)) & 3; int comps = f == 0 ? 2 : f == 1 ? 3 : f == 2 ? 4 : 1;
        e[n++] = (elem){0, off, (uint8_t)(comps - 1), 0, 5, (uint8_t)i}; off += 4 * comps;
    }
    return n;
}
static MTLVertexFormat vfmt(int t, uint8_t *is_int) {
    *is_int = 0;
    switch (t) {
    case 0: return MTLVertexFormatFloat; case 1: return MTLVertexFormatFloat2; case 2: return MTLVertexFormatFloat3; case 3: return MTLVertexFormatFloat4;
    case 4: return MTLVertexFormatUChar4Normalized_BGRA; case 5: *is_int = 1; return MTLVertexFormatUChar4;
    case 6: *is_int = 2; return MTLVertexFormatShort2; case 7: *is_int = 2; return MTLVertexFormatShort4;
    case 8: return MTLVertexFormatUChar4Normalized; case 9: return MTLVertexFormatShort2Normalized; case 10: return MTLVertexFormatShort4Normalized;
    case 11: return MTLVertexFormatUShort2Normalized; case 12: return MTLVertexFormatUShort4Normalized;
    case 13: return MTLVertexFormatUInt1010102Normalized; case 14: return MTLVertexFormatInt1010102Normalized;
    case 15: return MTLVertexFormatHalf2; case 16: return MTLVertexFormatHalf4;
    default: return MTLVertexFormatFloat4;
    }
}

/* ---------------- pipelines ---------------- */
typedef struct {
    uint32_t vs, ps, layout_id;           /* shader ids (0 = fixed function), decl id or 0x80000000|fvf */
    uint32_t strides[16], stepfn[16];
    shader_key vk, pk;
    ff_key ff;
    uint32_t rtfmt[4], dsfmt, stfmt;
    uint32_t blend[10];                    /* enable, src, dst, op, sep, srcA, dstA, opA, masks(4x4 bits), prim class */
} pkey;

static MTLBlendFactor bf(uint32_t b, int alpha) {
    switch (b) {
    case 1: return MTLBlendFactorZero; case 2: return MTLBlendFactorOne; case 3: return MTLBlendFactorSourceColor; case 4: return MTLBlendFactorOneMinusSourceColor;
    case 5: return MTLBlendFactorSourceAlpha; case 6: return MTLBlendFactorOneMinusSourceAlpha; case 7: return MTLBlendFactorDestinationAlpha;
    case 8: return MTLBlendFactorOneMinusDestinationAlpha; case 9: return MTLBlendFactorDestinationColor; case 10: return MTLBlendFactorOneMinusDestinationColor;
    case 11: return MTLBlendFactorSourceAlphaSaturated; case 14: return alpha ? MTLBlendFactorBlendAlpha : MTLBlendFactorBlendColor;
    case 15: return alpha ? MTLBlendFactorOneMinusBlendAlpha : MTLBlendFactorOneMinusBlendColor;
    default: return MTLBlendFactorOne;
    }
}
static MTLBlendOperation bop(uint32_t o) {
    switch (o) { case 2: return MTLBlendOperationSubtract; case 3: return MTLBlendOperationReverseSubtract; case 4: return MTLBlendOperationMin; case 5: return MTLBlendOperationMax; default: return MTLBlendOperationAdd; }
}

/* everything a Metal pipeline is made from, as plain data (the same draw state always gives the same bytes) */
typedef struct {
    char vs[48], ps[48];
    struct { uint16_t format, offset, buffer, used; } attr[31];
    struct { uint32_t stride, rate; uint16_t step, used; } layout[31];
    uint32_t rtfmt[4], dsfmt, stfmt, blend[10];
} pdesc;

/* Every shader is one Metal function in Resources/shaders.metallib, made when the app was built (tools/build_shaderlib.py):
   vs_/ps_<hash of its bytecode>, plus a suffix for draw-state variants; ffv_/ffp_<hash of the state> for fixed function.
   For missing variants, PE32 iOS uses its in-process translator and macOS can use shtool.
   If neither produces a function, report the missing name and skip the draw. */
/* where shaders the library lacks are recorded for the next build: PE2_LEARN_DIR, or (64-bit) the d3d9 folder of the
   app's learn folder, kept apart from the Direct3D 11 bytecode there. The 64-bit library is shaders9.metallib. */
#ifdef DAISY_W64
#define SHADERLIB @"shaders9"
static const char *learn_dir(void) {
    static char p[1024]; static int done; if (done) return p[0] ? p : 0; done = 1; const char *d = getenv("PE2_LEARN_DIR");
    if (d) snprintf(p, sizeof p, "%s", d); else if ((d = getenv("W64_LEARN_DIR"))) { snprintf(p, sizeof p, "%s/d3d9", d); mkdir(p, 0755); }
    return p[0] ? p : 0;
}
#else
#define SHADERLIB @"shaders"
static const char *learn_dir(void) {
    const char *d = getenv("PE2_LEARN_DIR");
#ifdef DAISY_IOS_D3D9
    /* kept with the app's data, so what one run had to compile the next can compile before it is drawn */
    static char p[1100]; extern const char *pe2_root;
    if (!d && !p[0] && pe2_root) { snprintf(p, sizeof p, "%s/learn", pe2_root); mkdir(p, 0755); strlcat(p, "/d3d9", sizeof p); mkdir(p, 0755); }
    if (!d && p[0]) d = p;
#endif
    return d;
}
#endif
static uint64_t fnv64(const void *p, size_t n) { const uint8_t *b = p; uint64_t h = 0xcbf29ce484222325ull; while (n--) { h ^= *b++; h *= 0x100000001b3ull; } return h; }
static id<MTLLibrary> g_aot; static int g_aot_tried; static id<MTLDevice> g_srcdev;
/* A program converted on a Mac without the Metal compiler carries its shaders as Metal source instead of a compiled
   library: one file per function in Resources/<library>-src, written when it was converted. The system compiles
   each on first use. Nothing is translated here: the source is already Metal. */
static id<MTLFunction> source_function(NSString *name) {
    static NSMutableDictionary *seen; if (!seen) seen = [NSMutableDictionary new];
    id c = seen[name]; if (c) return c == (id)NSNull.null ? nil : [c retain];   /* the caller owns what it gets and releases it; the cache keeps its own reference */
    NSString *p = [[NSBundle mainBundle] pathForResource:name ofType:@"metal" inDirectory:SHADERLIB @"-src"]; id<MTLFunction> f = nil;
    if (!p && learn_dir()) { p = [NSString stringWithFormat:@"%s/%@.metal", learn_dir(), name]; if (access(p.fileSystemRepresentation, R_OK)) p = nil; }
    NSString *src = p ? [NSString stringWithContentsOfFile:p encoding:NSUTF8StringEncoding error:nil] : nil;
    if (src) {
        if (!g_srcdev) g_srcdev = MTLCreateSystemDefaultDevice();
        MTLCompileOptions *o = [MTLCompileOptions new]; o.fastMathEnabled = NO; NSError *e = nil;   /* as the library build: no fast math */
        id<MTLLibrary> l = [g_srcdev newLibraryWithSource:small_source(src) options:o error:&e]; f = small_first(l, name); [l release]; [o release];   /* the function keeps its library */
        if (!f) fprintf(stderr, "d3d: shader source %s did not compile: %s\n", name.UTF8String, e.localizedDescription.UTF8String ?: "no such function");
    }
    if (f || src) seen[name] = f ?: (id)NSNull.null;   /* a name with no source yet may get one (make_source) */
    return f;
}
/* A shader the program has not used before: its recipe (learn) is turned into Metal source by the converter's shader
   tool, which the converter leaves in the app bundle (Contents/Helpers/shtool). The program itself holds no shader
   rewriter; it only starts the tool and has the system compile the result. */
#include <spawn.h>
#include <sys/wait.h>
extern char **environ;
static id<MTLFunction> make_source(const char *name) {
    const char *dir = learn_dir(); if (!dir) return nil;
    NSString *tool = [[NSBundle mainBundle].bundlePath stringByAppendingPathComponent:@"Contents/Helpers/shtool"];
    if (access(tool.fileSystemRepresentation, X_OK)) return nil;
    char rec[1100], out[1100], tmp[1100]; snprintf(rec, sizeof rec, "%s/%s.recipe", dir, name); snprintf(out, sizeof out, "%s/%s.metal", dir, name); snprintf(tmp, sizeof tmp, "%s.tmp", out);
    if (access(rec, R_OK)) return nil;
    char *argv[] = {(char *)tool.fileSystemRepresentation, rec, tmp, (char *)name, 0}; pid_t pid; int st = 0;
    if (posix_spawn(&pid, argv[0], 0, 0, argv, environ) || waitpid(pid, &st, 0) < 0 || !WIFEXITED(st) || WEXITSTATUS(st)) { unlink(tmp); return nil; }
    rename(tmp, out);
    return source_function([NSString stringWithUTF8String:name]);
}
static void report_missing(const char *name) { static int misses; if (misses++ < 40) fprintf(stderr, "d3d: MISSING SHADER %s\n", name); }
static void load_library(device *d) {
    if (g_aot_tried) return;
    g_aot_tried = 1; if (d) g_srcdev = d->dev;
    NSString *p = [[NSBundle mainBundle] pathForResource:SHADERLIB ofType:@"metallib"];
    NSError *e = nil;
    id<MTLDevice> dev = d ? d->dev : MTLCreateSystemDefaultDevice();
    if (p) g_aot = [dev newLibraryWithURL:[NSURL fileURLWithPath:p] error:&e];
    fprintf(stderr, "d3d: shader library %s (%lu functions)\n", g_aot ? "loaded" : "NOT FOUND", g_aot ? (unsigned long)g_aot.functionNames.count : 0ul);
}
static void learn(const char *name, uint32_t kind, const shader_key *k, const vlink *l, const ff_key *f, const uint32_t *code, uint32_t n) {
    const char *dir = learn_dir(); if (!dir) return;
    char path[1024]; snprintf(path, sizeof path, "%s/%s.recipe", dir, name); if (access(path, F_OK) == 0) return;
    shader_recipe r; memset(&r, 0, sizeof r); r.magic = SHADER_RECIPE_MAGIC; r.kind = kind; r.ncode = n; snprintf(r.name, sizeof r.name, "%s", name);
    if (k) r.key = *k; if (l) r.link = *l; if (f) r.ff = *f;
    char tmp[1040]; snprintf(tmp, sizeof tmp, "%s.tmp", path);   /* whole or absent: it is never written again */
    FILE *o = fopen(tmp, "wb"); if (!o) return;
    int ok = fwrite(&r, sizeof r, 1, o) == 1 && (!n || fwrite(code, 4, n, o) == n); ok &= !fclose(o);
    if (!ok || rename(tmp, path)) unlink(tmp);
}
#ifdef DAISY_IOS_D3D9
/* iOS has no external shtool. Compile only missing variants, then reuse by recipe name. */
static id<MTLFunction> compile_msl(id<MTLDevice> dev, NSString *key, NSString *entry, char *source) {
    if (!source) return nil;
    double t0 = CACurrentMediaTime();
    MTLCompileOptions *opts = [MTLCompileOptions new];
    opts.fastMathEnabled = NO;
    NSError *err = nil;
    id<MTLLibrary> lib = [dev newLibraryWithSource:small_source([NSString stringWithUTF8String:source]) options:opts error:&err];
    free(source);
    id<MTLFunction> fn = small_first(lib, entry);
    fprintf(stderr, "d3d: variant %s %s (%.0f ms)\n", key.UTF8String, fn ? "compiled" : (err.localizedDescription.UTF8String ?: "missing"), 1e3 * (CACurrentMediaTime() - t0));
    [lib release];
    [opts release];
    return fn;
}

/* Pipelines met on earlier runs. A pipeline is first made when a draw needs it (make_later), and which states a
   game combines is only known by playing it. Each one made is appended to <root>/pipelines.cache as a pdesc, and the
   next launch makes them all again on background threads, ahead of the draws that need them. Shaders are named, not
   stored: they come from the library, or from the recipe learn() kept when the library lacked them. */
typedef struct { uint32_t magic, size; uint64_t sum; pdesc d; } pipe_rec;
#define PIPE_MAGIC 0x31504344u
#define PIPE_MAX 8192              /* bounds the file and what a launch prepares */
static pthread_mutex_t g_warm_lock = PTHREAD_MUTEX_INITIALIZER;   /* guards the two dictionaries */
static NSMutableDictionary *g_warm_pipes, *g_warm_fns, *g_making;   /* pdesc -> pipeline or NSNull (recorded, not ready); name -> function; pdesc or name being made now, a pdesc that failed, or name -> NSNull that failed */
static MTLRenderPipelineDescriptor *pipe_descriptor(const pdesc *k, id<MTLFunction> vf, id<MTLFunction> pf);
static id<MTLFunction> warmed_function(NSString *name) {
    pthread_mutex_lock(&g_warm_lock); id<MTLFunction> f = [g_warm_fns[name] retain]; pthread_mutex_unlock(&g_warm_lock); return f;
}
#ifdef DAISY_IOS_D3D9
/* Three queues for what a draw needs and nothing has made yet: more would take the fast cores the game runs on. */
static dispatch_queue_t maker(void) {
    static dispatch_queue_t q[3]; static unsigned turn;
    if (!q[0]) for (int i = 0; i < 3; i++) q[i] = dispatch_queue_create("daisy.pipelines", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
    return q[turn++ % 3];
}
enum { FN_NEW, FN_MAKING, FN_FAILED };
static int function_state(NSString *name) {
    pthread_mutex_lock(&g_warm_lock); id s = g_making[name]; pthread_mutex_unlock(&g_warm_lock); return !s ? FN_NEW : s == (id)NSNull.null ? FN_FAILED : FN_MAKING;
}
static void function_is(NSString *name, id state) { pthread_mutex_lock(&g_warm_lock); g_making[name] = state; pthread_mutex_unlock(&g_warm_lock); }
/* A function no run has made before, from its Metal source. With later the draw can be left out: the source is compiled
   away from the game's thread, *later is set, and a draw after that finds the function in g_warm_fns. */
static id<MTLFunction> make_function(device *d, NSString *name, NSString *entry, char *source, int *later) {
    if (!source || !later) {
        id<MTLFunction> f = compile_msl(d->dev, name, entry, source);
        if (!f) function_is(name, NSNull.null);                                             /* not tried again */
        return f;
    }
    *later = 1; function_is(name, @1);
    id<MTLDevice> dev = d->dev;
    dispatch_async(maker(), ^{ @autoreleasepool {
        id<MTLFunction> f = compile_msl(dev, name, entry, source);
        pthread_mutex_lock(&g_warm_lock);
        if (f) { g_warm_fns[name] = f; [g_making removeObjectForKey:name]; } else g_making[name] = NSNull.null;
        pthread_mutex_unlock(&g_warm_lock); [f release];
    } });
    return nil;
}
#endif
static id<MTLFunction> recipe_function(id<MTLDevice> dev, NSString *name) {
    const char *dir = learn_dir(); if (!dir) return nil;
    NSData *file = [NSData dataWithContentsOfFile:[NSString stringWithFormat:@"%s/%@.recipe", dir, name]];
    const shader_recipe *r = file.bytes;
    if (file.length < sizeof *r || r->magic != SHADER_RECIPE_MAGIC || r->kind > 3 || r->ncode > 1u << 20 || file.length != sizeof *r + 4ull * r->ncode ||
        strnlen(r->name, sizeof r->name) == sizeof r->name || strcmp(r->name, name.UTF8String)) return nil;
    const vlink *link = r->link.n > 0 && r->link.n <= 32 ? &r->link : NULL;
    if (r->kind >= 2) return compile_msl(dev, name, r->kind == 2 ? @"vs_main" : @"ps_main", r->kind == 2 ? ff_vs_msl(&r->ff, link) : ff_ps_msl(&r->ff));
    shader_key k = r->key; char err[512] = {0};
    if (strlen(r->name) >= sizeof k.fname) return nil;
    snprintf(k.fname, sizeof k.fname, "%s", r->name);
    return compile_msl(dev, name, name, shader_to_msl((const uint32_t *)(r + 1), r->ncode, &k, link, err, sizeof err));
}
static id<MTLFunction> warm_function(id<MTLDevice> dev, const char *cname) {
    NSString *name = [NSString stringWithUTF8String:cname]; if (!name) return nil;
    id<MTLFunction> f = warmed_function(name); if (f) return f;
    f = [g_aot newFunctionWithName:name];
    if (!f) f = recipe_function(dev, name);
    if (f) { pthread_mutex_lock(&g_warm_lock); g_warm_fns[name] = f; pthread_mutex_unlock(&g_warm_lock); }
    return f;
}
static const char *pipe_file(void) {
    static char p[1100]; extern const char *pe2_root;
    if (!p[0] && pe2_root) snprintf(p, sizeof p, "%s/pipelines.cache", pe2_root);
    return p[0] ? p : 0;
}
void d3d_warm_start(device *d) {
    if (g_warm_pipes) return;
    load_library(d);
    g_warm_pipes = [NSMutableDictionary new]; g_warm_fns = [NSMutableDictionary new]; g_making = [NSMutableDictionary new];
    if (!pipe_file()) return;
    NSString *path = [NSString stringWithUTF8String:pipe_file()];
    NSMutableArray *todo = [NSMutableArray new];
    @autoreleasepool {
        NSData *file = [NSData dataWithContentsOfFile:path]; size_t n = file.length / sizeof(pipe_rec), bad = file.length % sizeof(pipe_rec) != 0;
        const pipe_rec *r = file.bytes;
        for (size_t i = 0; i < n && i < PIPE_MAX; i++) {
            if (r[i].magic != PIPE_MAGIC || r[i].size != sizeof(pdesc) || r[i].sum != fnv64(&r[i].d, sizeof(pdesc))) { bad = 1; continue; }
            NSData *key = [NSData dataWithBytes:&r[i].d length:sizeof(pdesc)];
            if (!g_warm_pipes[key]) { g_warm_pipes[key] = [NSNull null]; [todo addObject:key]; }
        }
        if (bad) {                 /* cut short, damaged or from another version: keep the records that are whole */
            NSMutableData *good = [NSMutableData data];
            for (NSData *key in todo) { pipe_rec q; memset(&q, 0, sizeof q); q.magic = PIPE_MAGIC; q.size = sizeof(pdesc); memcpy(&q.d, key.bytes, sizeof(pdesc)); q.sum = fnv64(&q.d, sizeof(pdesc)); [good appendBytes:&q length:sizeof q]; }
            [good writeToFile:path atomically:YES];
        }
    }
    if (!todo.count) { [todo release]; return; }
    fprintf(stderr, "d3d: preparing %lu pipelines from earlier runs\n", (unsigned long)todo.count);
    /* two low-priority workers: the game is loading at the same time */
    id<MTLDevice> dev = d->dev; double t0 = CACurrentMediaTime();
    static _Atomic uint32_t next, made; dispatch_group_t grp = dispatch_group_create(); dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_UTILITY, 0);
    for (int w = 0; w < 2; w++) dispatch_group_async(grp, q, ^{
        for (uint32_t i; (i = atomic_fetch_add(&next, 1)) < todo.count;) @autoreleasepool {
            NSData *key = todo[i]; const pdesc *k = key.bytes;
            pthread_mutex_lock(&g_warm_lock); int have = g_warm_pipes[key] != (id)[NSNull null]; pthread_mutex_unlock(&g_warm_lock);
            if (have) continue;                              /* the game drew with it first */
            id<MTLFunction> vf = warm_function(dev, k->vs), pf = warm_function(dev, k->ps); id<MTLRenderPipelineState> p = nil;
            if (vf && pf) p = [dev newRenderPipelineStateWithDescriptor:pipe_descriptor(k, vf, pf) error:nil];
            [vf release]; [pf release];
            if (p) { pthread_mutex_lock(&g_warm_lock); g_warm_pipes[key] = p; pthread_mutex_unlock(&g_warm_lock); [p release]; atomic_fetch_add(&made, 1); }
        }
    });
    dispatch_group_notify(grp, q, ^{ fprintf(stderr, "d3d: %u of %lu pipelines ready after %.1f s\n", atomic_load(&made), (unsigned long)todo.count, CACurrentMediaTime() - t0); [todo release]; });
    dispatch_release(grp);
}
static id<MTLRenderPipelineState> warmed_pipeline(NSData *key) {
    pthread_mutex_lock(&g_warm_lock); id p = [[g_warm_pipes[key] retain] autorelease]; pthread_mutex_unlock(&g_warm_lock);
    return p == [NSNull null] ? nil : p;
}
static void remember_pipeline(NSData *key, id<MTLRenderPipelineState> p) {
    pthread_mutex_lock(&g_warm_lock);
    int known = g_warm_pipes[key] != nil; size_t n = g_warm_pipes.count; g_warm_pipes[key] = p;
    pthread_mutex_unlock(&g_warm_lock);
    if (known || n >= PIPE_MAX || !pipe_file()) return;
    pipe_rec r; memset(&r, 0, sizeof r); r.magic = PIPE_MAGIC; r.size = sizeof(pdesc); memcpy(&r.d, key.bytes, sizeof(pdesc)); r.sum = fnv64(&r.d, sizeof(pdesc));
    int fd = open(pipe_file(), O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0644);
    if (fd >= 0) { (void)!write(fd, &r, sizeof r); close(fd); }
}
/* Make a pipeline away from the game's thread.
   Returns 1 when this call started it, 0 when it was under way. */
static int make_later(device *d, NSData *key, id<MTLFunction> vf, id<MTLFunction> pf) {
    pthread_mutex_lock(&g_warm_lock); int known = g_making[key] != nil; if (!known) g_making[key] = @1; pthread_mutex_unlock(&g_warm_lock);
    if (known) return 0;
    id<MTLDevice> dev = d->dev; MTLRenderPipelineDescriptor *pd = pipe_descriptor(key.bytes, vf, pf);
    dispatch_async(maker(), ^{ @autoreleasepool {
        NSError *e = nil; id<MTLRenderPipelineState> p = warmed_pipeline(key) ? nil : [dev newRenderPipelineStateWithDescriptor:pd error:&e];
        if (p) { remember_pipeline(key, p); [p release]; }
        else if (e) { static _Atomic int shown; if (shown++ < 6) fprintf(stderr, "d3d: pipeline failed: %s\n", e.localizedDescription.UTF8String); return; }   /* stays in g_making: not tried again */
        pthread_mutex_lock(&g_warm_lock); [g_making removeObjectForKey:key]; pthread_mutex_unlock(&g_warm_lock);
    } });
    return 1;
}
/* May this draw be left out while its pipeline or its shaders are made? Then an object appears a moment late and the game never stops
   for it. Only depth-tested drawing into targets that are drawn again every frame or two: a picture made once (a
   cached reflection, a static shadow map) would stay wrong, and a full-screen step left out would blank the frame. */
static int drawn_often(res *surf, uint64_t frame) {
    res *t = surf->parent ? surf->parent : surf;
    if (t->drawn != frame) { t->drawn_run = t->drawn && frame - t->drawn <= 2 ? t->drawn_run + 1 : 0; t->drawn = frame; }
    return t->drawn_run >= 3;
}
static int may_skip(device *d, res *ds, uint64_t frame) {
    int often = 1;                              /* every target is counted, whatever the first one says */
    for (int i = 0; i < 4; i++) if (d->rt[i]) often &= drawn_often(d->rt[i], frame);
    if (ds) often &= drawn_often(ds, frame);
    return often && ds && d->s.rs[7];
}
#endif
/* later: NULL when the draw needs the function now; else set when it is being made and the draw has to be left out */
static id<MTLFunction> shader_function(device *d, res *sh, const shader_key *k0, res *ps_for_link, char *name, int *later) {
    load_library(d);
    shader_key k = *k0;
    vlink link = {0};
    uint32_t variant = 0;
    if (sh->info.ps) {
        /* only what changes the generated code counts, normalized so the common case (2D, not projected, no
           shadow compare) is variant 0: the name the creation-time harvest precompiles */
        uint8_t kinds[16] = {0};
        for (int i = 0; i < 16; i++) if ((sh->info.samp_used >> i & 1) && !sh->info.samp_type[i] && (k.samp_kind[i] == 3 || k.samp_kind[i] == 4)) kinds[i] = k.samp_kind[i];
        uint16_t dm = k.depth_mask & sh->info.samp_used, pm = sh->info.major < 2 ? k.proj_mask & sh->info.samp_used : 0;
        k.depth_mask = dm; k.proj_mask = pm; for (int i = 0; i < 16; i++) k.samp_kind[i] = kinds[i] ? kinds[i] : 2;
        int any = dm || pm; for (int i = 0; i < 16; i++) any |= kinds[i];
        if (any) variant = (uint32_t)fnv64(kinds, 16) ^ dm * 40503u ^ pm * 2654435761u;
    } else {
        if (k.points) variant ^= 0x9e3779b9u;
        if (sh->info.major >= 3 && ps_for_link && !vlink_covers(&sh->info.link, &ps_for_link->info.link)) { link = ps_for_link->info.link; variant ^= (uint32_t)fnv64(&link, sizeof link); }
    }
    snprintf(name, 48, "%s_%016llx", sh->info.ps ? "ps" : "vs", fnv64(sh->code, 4 * sh->ncode));
    if (variant) snprintf(name + strlen(name), 48 - strlen(name), "_v%08x", variant);
    NSString *ns = [NSString stringWithUTF8String:name];
    id<MTLFunction> cached = d->libs[ns];
    if (cached) return [cached retain];
#ifdef DAISY_IOS_D3D9
    int made = function_state(ns);
    if (made == FN_FAILED) return nil;
    if (made == FN_MAKING && later) { *later = 1; return nil; }
#endif
    if (g_aot) { id<MTLFunction> f = [g_aot newFunctionWithName:ns]; if (f) { d->libs[ns] = f; return f; } }
    { id<MTLFunction> f = source_function(ns); if (f) return f; }
    learn(name, sh->info.ps ? 1 : 0, &k, &link, 0, sh->code, sh->ncode);
#ifdef DAISY_IOS_D3D9
    id<MTLFunction> fn = warmed_function(ns);
    if (!fn && strlen(name) < sizeof k.fname) {
        snprintf(k.fname, sizeof k.fname, "%s", name);
        char err[512] = {0};
        char *src = shader_to_msl(sh->code, sh->ncode, &k, link.n ? &link : NULL, err, sizeof err);
        if (!src) fprintf(stderr, "d3d: cannot translate %s: %s\n", name, err);
        int wait = 0;                /* only this one: the other function of the pair may be waited for already */
        fn = make_function(d, ns, ns, src, later ? &wait : NULL);
        if (wait) { *later = 1; return nil; }
    }
    if (fn) d->libs[ns] = fn;
#else
    id<MTLFunction> fn = make_source(name);
#endif
    if (!fn) report_missing(name);
    return fn;
}
static id<MTLFunction> ff_function(device *d, const ff_key *f, const vlink *link, int ps, char *name, int *later) {
    struct { ff_key f; vlink l; } key; memset(&key, 0, sizeof key); key.f = *f; if (!ps) key.l = *link;
    snprintf(name, 48, "%s_%016llx", ps ? "ffp" : "ffv", fnv64(&key, sizeof key));
    NSString *ns = [NSString stringWithUTF8String:name];
    id<MTLFunction> fn = d->libs[ns];
    if (fn) return [fn retain];
#ifdef DAISY_IOS_D3D9
    int made = function_state(ns);
    if (made == FN_FAILED) return nil;
    if (made == FN_MAKING && later) { *later = 1; return nil; }
#endif
    fn = [g_aot newFunctionWithName:ns];
    if (!fn) fn = source_function(ns);
    if (!fn) {
        learn(name, ps ? 3 : 2, 0, link, f, 0, 0);
#ifdef DAISY_IOS_D3D9
        fn = warmed_function(ns);
        int wait = 0;                /* only this one: the other function of the pair may be waited for already */
        if (!fn) fn = make_function(d, ns, ps ? @"ps_main" : @"vs_main", ps ? ff_ps_msl(f) : ff_vs_msl(f, link->n ? link : NULL), later ? &wait : NULL);
        if (wait) { *later = 1; return nil; }
        if (fn) d->libs[ns] = fn;
#else
        fn = make_source(name);
#endif
        if (!fn) report_missing(name);
    }
    return fn;
}
/* PE2_LEARN_DIR: every shader the game creates, drawn or not */
void d3d_harvest_shader(res *sh) {
#ifdef DAISY_IOS_D3D9
    if (!TARGET_OS_MACCATALYST) return;   /* a phone keeps only what it drew and had to compile; the Mac app also collects for the next build */
#endif
    if (!learn_dir()) return;
    load_library(0); shader_key k; memset(&k, 0, sizeof k); memset(k.attr_slot, -1, sizeof k.attr_slot);
    for (int i = 0; i < 16; i++) k.samp_kind[i] = 2;
    char name[48]; snprintf(name, sizeof name, "%s_%016llx", sh->info.ps ? "ps" : "vs", fnv64(sh->code, 4 * sh->ncode));
    static NSSet *have; if (!have) have = [[NSSet alloc] initWithArray:g_aot.functionNames ?: @[]];
    if ([have containsObject:[NSString stringWithUTF8String:name]]) return;
    if ([[NSBundle mainBundle] pathForResource:[NSString stringWithUTF8String:name] ofType:@"metal" inDirectory:SHADERLIB @"-src"]) return;   /* carried as source */
    vlink none = {0}; learn(name, sh->info.ps ? 1 : 0, &k, &none, 0, sh->code, sh->ncode);
}
/* Only include state actually read by the Metal descriptor or shader.
   Bindings still use the complete draw state, even on a cache hit. */
static NSData *pipeline_key(const pkey *k, const elem *el, int nel, res *ps) {
    pkey key = *k;
    uint32_t streams = 0;
    for (int i = 0; i < nel; i++) streams |= 1u << el[i].stream;
    for (int i = 0; i < 16; i++) {
        if (!(streams & (1u << i))) key.strides[i] = key.stepfn[i] = 0;
        if (ps && (!(ps->info.samp_used & (1u << i)) || ps->info.samp_type[i] ||
                   key.pk.samp_kind[i] == 2)) key.pk.samp_kind[i] = 0;
    }
    if (ps) {
        key.pk.depth_mask &= ps->info.samp_used;
        key.pk.proj_mask &= ps->info.major < 2 ? ps->info.samp_used : 0;
    }
    if (!key.blend[0]) memset(key.blend+1, 0, 7*sizeof(uint32_t));
    else if (!key.blend[4]) memset(key.blend+5, 0, 3*sizeof(uint32_t));
    for (int i = 0; i < 4; i++) if (!key.rtfmt[i]) key.blend[8] &= ~(0xfu << (4*i));
    return [NSData dataWithBytes:&key length:sizeof key];
}

static MTLRenderPipelineDescriptor *pipe_descriptor(const pdesc *k, id<MTLFunction> vf, id<MTLFunction> pf) {
    MTLRenderPipelineDescriptor *pd = [[MTLRenderPipelineDescriptor new] autorelease];
    uint32_t small = 0; for (int i = 0; i < 4; i++) small |= small_kind((MTLPixelFormat)k->rtfmt[i]) << 2 * i;
    pd.vertexFunction = vf; pd.fragmentFunction = small_for(pf, small);
    MTLVertexDescriptor *vd = [MTLVertexDescriptor vertexDescriptor];
    for (int i = 0; i < 31; i++) {
        if (k->attr[i].used) { vd.attributes[i].format = (MTLVertexFormat)k->attr[i].format; vd.attributes[i].offset = k->attr[i].offset; vd.attributes[i].bufferIndex = k->attr[i].buffer; }
        if (k->layout[i].used) { vd.layouts[i].stepFunction = (MTLVertexStepFunction)k->layout[i].step; vd.layouts[i].stepRate = k->layout[i].rate; vd.layouts[i].stride = k->layout[i].stride; }
    }
    pd.vertexDescriptor = vd;
    for (int i = 0; i < 4; i++) {
        if (!k->rtfmt[i]) continue;
        MTLRenderPipelineColorAttachmentDescriptor *ca = pd.colorAttachments[i];
        ca.pixelFormat = (MTLPixelFormat)k->rtfmt[i];
        uint32_t mask = (k->blend[8] >> (4 * i)) & 0xf;
        ca.writeMask = (mask & 1 ? MTLColorWriteMaskRed : 0) | (mask & 2 ? MTLColorWriteMaskGreen : 0) | (mask & 4 ? MTLColorWriteMaskBlue : 0) | (mask & 8 ? MTLColorWriteMaskAlpha : 0);
        if (k->blend[0]) {
            uint32_t s = k->blend[1], dd = k->blend[2];
            if (s == 12) { s = 5; dd = 6; } else if (s == 13) { s = 6; dd = 5; }
            ca.blendingEnabled = YES;
            ca.sourceRGBBlendFactor = bf(s, 0); ca.destinationRGBBlendFactor = bf(dd, 0); ca.rgbBlendOperation = bop(k->blend[3]);
            if (k->blend[4]) { ca.sourceAlphaBlendFactor = bf(k->blend[5], 1); ca.destinationAlphaBlendFactor = bf(k->blend[6], 1); ca.alphaBlendOperation = bop(k->blend[7]); }
            else { ca.sourceAlphaBlendFactor = bf(s, 1); ca.destinationAlphaBlendFactor = bf(dd, 1); ca.alphaBlendOperation = bop(k->blend[3]); }
        }
    }
    pd.depthAttachmentPixelFormat = (MTLPixelFormat)k->dsfmt;
    pd.stencilAttachmentPixelFormat = (MTLPixelFormat)k->stfmt;
    if (k->blend[9]) pd.inputPrimitiveTopology = MTLPrimitiveTopologyClassPoint;
    return pd;
}
/* *later: in, whether the draw can be left out; out, whether it has to be because the pipeline is not ready */
static id<MTLRenderPipelineState> make_pipeline(device *d, const pkey *k, NSData *key, const elem *el, int nel, res *vs, res *ps, int *later) {
    int can = *later, wait = 0, *w = NULL; *later = 0; (void)can;
#ifdef DAISY_IOS_D3D9
    if (can && g_making) w = &wait;
#endif
    pdesc q; memset(&q, 0, sizeof q);
    double t0 = CACurrentMediaTime();
    id<MTLFunction> vf = vs ? shader_function(d, vs, &k->vk, ps, q.vs, w) : nil, pf = ps ? shader_function(d, ps, &k->pk, 0, q.ps, w) : nil;
    if (!vs || !ps) {
        load_library(d); vlink link = {0}; if (ps) link = ps->info.link;
        if (!vs) vf = ff_function(d, &k->ff, &link, 0, q.vs, w);
        if (!ps) pf = ff_function(d, &k->ff, &link, 1, q.ps, w);
    }
    double t1 = CACurrentMediaTime(); d->t_shader += t1 - t0;
    if (!vf || !pf) { [vf release]; [pf release]; *later = wait; return nil; }
    /* elements go to the fixed slots the shaders read (attr_slot_for); inputs the layout lacks read (0,0,0,1) */
    uint32_t used_streams = 0, slots = 0;
    for (int i = 0; i < nel; i++) {
        int sl = attr_slot_for(el[i].usage, el[i].index);
        if (sl < 0 || (slots >> sl & 1)) continue;
        slots |= 1u << sl;
        uint8_t isint; q.attr[sl].format = (uint16_t)vfmt(el[i].type, &isint);
        q.attr[sl].offset = el[i].offset; q.attr[sl].buffer = 16 + el[i].stream; q.attr[sl].used = 1;
        used_streams |= 1u << el[i].stream;
    }
    uint32_t want = 0;
    if (vs) { for (int v = 0; v < 16; v++) if (vs->info.vin_used[v]) { int sl = attr_slot_for(vs->info.vin_usage[v], vs->info.vin_index[v]); if (sl >= 0) want |= 1u << sl; } }
    else { want = 1; for (int i = 0; i < 8; i++) if (k->ff.attr_tex[i] >= 0) want |= 1u << (10 + i); if (k->ff.attr_diffuse >= 0) want |= 1u << 5; if (k->ff.attr_specular >= 0) want |= 1u << 6; }
    int defaults = 0;
    for (int sl = 0; sl < 31; sl++) if ((want >> sl & 1) && !(slots >> sl & 1)) {
        q.attr[sl].format = (uint16_t)MTLVertexFormatFloat4; q.attr[sl].buffer = ATTR_DEFAULT_BUFFER; q.attr[sl].used = 1; defaults = 1;
    }
    /* a layout no attribute reads is an error on Apple's drivers (assertion at pipeline creation on an M1) */
    if (defaults) { q.layout[ATTR_DEFAULT_BUFFER].step = MTLVertexStepFunctionConstant; q.layout[ATTR_DEFAULT_BUFFER].stride = 16; q.layout[ATTR_DEFAULT_BUFFER].used = 1; }
    for (int s = 0; s < 15; s++) if (used_streams >> s & 1) {
        uint32_t st = k->strides[s];
        q.layout[16 + s].used = 1;
        if (!st) { q.layout[16 + s].step = MTLVertexStepFunctionConstant; q.layout[16 + s].stride = 16; }
        else {
            q.layout[16 + s].stride = (st + 3) & ~3u;
            q.layout[16 + s].step = k->stepfn[s] ? MTLVertexStepFunctionPerInstance : MTLVertexStepFunctionPerVertex;
            q.layout[16 + s].rate = k->stepfn[s] ? k->stepfn[s] : 1;
        }
    }
    /* the draw state as pipeline_key reduced it, so states that make the same pipeline are one record */
    const pkey *n = key.bytes;
    memcpy(q.rtfmt, n->rtfmt, sizeof q.rtfmt); q.dsfmt = n->dsfmt; q.stfmt = n->stfmt; memcpy(q.blend, n->blend, sizeof q.blend);
    NSError *e = nil; id<MTLRenderPipelineState> p = nil;
#ifdef DAISY_IOS_D3D9
    NSData *desc = [NSData dataWithBytes:&q length:sizeof q];
    p = [warmed_pipeline(desc) retain];
    if (!p && can && g_making) {
        d->n_pipe += make_later(d, desc, vf, pf); *later = 1; [vf release]; [pf release];
        return nil;
    }
    if (!p) {
#endif
        p = [d->dev newRenderPipelineStateWithDescriptor:pipe_descriptor(&q, vf, pf) error:&e];
        d->n_pipe++; d->t_pipe += CACurrentMediaTime() - t1;
#ifdef DAISY_IOS_D3D9
        if (p) remember_pipeline(desc, p);
    }
#endif
    [vf release]; [pf release];
    if (!p) { static int shown; if (shown++ < 6) fprintf(stderr, "d3d: pipeline failed (vs %u ps %u): %s\n", vs ? vs->sh_id : 0, ps ? ps->sh_id : 0, e.localizedDescription.UTF8String); }
    return p;
}
static id<MTLRenderPipelineState> pipeline_slow(device *d, pkey *k, const elem *el, int nel, res *vs, res *ps, int later) {
    NSData *key = pipeline_key(k, el, nel, ps);
    id<MTLRenderPipelineState> p = d->pipes[key];
    if (p) return (id)p == (id)[NSNull null] ? nil : p;
    p = make_pipeline(d, k, key, el, nel, vs, ps, &later);
    if (later) { d->n_skip++; return nil; }
    d->pipes[key] = p ? (id)p : (id)[NSNull null]; [p release];
    return p;
}
/* Thousands of draws a frame reuse a few hundred states: find those by the raw state, without building a key object. */
static id<MTLRenderPipelineState> pipeline(device *d, pkey *k, const elem *el, int nel, res *vs, res *ps, int later) {
    enum { N = 1024 };
    static struct { pkey k; id<MTLRenderPipelineState> p; } *seen; static device *owner;
    if (owner != d) { free(seen); seen = calloc(N, sizeof *seen); owner = d; }   /* shader ids start again with a device */
    _Static_assert(sizeof(pkey) % 4 == 0, "hashed as words");
    uint64_t h = 0; const uint32_t *w = (const uint32_t *)k;
    for (size_t i = 0; i < sizeof *k / 4; i++) h = (h ^ w[i]) * 0x9e3779b97f4a7c15ull, h ^= h >> 32;
    uint32_t at = h & (N - 1);
    if (seen && seen[at].p && !memcmp(&seen[at].k, k, sizeof *k)) return seen[at].p;
    id<MTLRenderPipelineState> p = pipeline_slow(d, k, el, nel, vs, ps, later);
    if (p && seen) { seen[at].k = *k; seen[at].p = p; }                        /* d->pipes keeps it */
    return p;
}

static id<MTLDepthStencilState> dsstate(device *d, int has_depth, int has_stencil) {
    uint32_t *rs = d->s.rs;
    uint64_t k = 0;
    int zen = has_depth && rs[7], sten = has_stencil && rs[52];
    k = (uint64_t)zen | (uint64_t)(zen && rs[14]) << 1 | (uint64_t)(rs[23] & 15) << 2;
    if (sten) k |= 1ull << 6 | (uint64_t)(rs[53] & 15) << 7 | (uint64_t)(rs[54] & 15) << 11 | (uint64_t)(rs[55] & 15) << 15 | (uint64_t)(rs[56] & 15) << 19 |
                   (uint64_t)(rs[58] & 0xff) << 23 | (uint64_t)(rs[59] & 0xff) << 31 | (uint64_t)(rs[185] != 0) << 39 |
                   (uint64_t)(rs[186] & 15) << 40 | (uint64_t)(rs[187] & 15) << 44 | (uint64_t)(rs[188] & 15) << 48 | (uint64_t)(rs[189] & 15) << 52;
    NSNumber *key = @(k);
    id<MTLDepthStencilState> s = d->dss[key];
    if (s) return s;
    MTLDepthStencilDescriptor *dd = [MTLDepthStencilDescriptor new];
    dd.depthCompareFunction = zen ? (MTLCompareFunction)((rs[23] ? rs[23] : 1) - 1) : MTLCompareFunctionAlways;
    dd.depthWriteEnabled = zen && rs[14];
    if (sten) {
        MTLStencilDescriptor *f = [MTLStencilDescriptor new];
        f.stencilFailureOperation = (MTLStencilOperation)(rs[53] - 1); f.depthFailureOperation = (MTLStencilOperation)(rs[54] - 1);
        f.depthStencilPassOperation = (MTLStencilOperation)(rs[55] - 1); f.stencilCompareFunction = (MTLCompareFunction)(rs[56] - 1);
        f.readMask = rs[58] & 0xff; f.writeMask = rs[59] & 0xff;
        dd.frontFaceStencil = f;
        if (rs[185]) {
            MTLStencilDescriptor *b = [MTLStencilDescriptor new];
            b.stencilFailureOperation = (MTLStencilOperation)(rs[186] - 1); b.depthFailureOperation = (MTLStencilOperation)(rs[187] - 1);
            b.depthStencilPassOperation = (MTLStencilOperation)(rs[188] - 1); b.stencilCompareFunction = (MTLCompareFunction)(rs[189] - 1);
            b.readMask = rs[58] & 0xff; b.writeMask = rs[59] & 0xff;
            dd.backFaceStencil = b; [b release];
        } else dd.backFaceStencil = f;
        [f release];
    }
    s = [d->dev newDepthStencilStateWithDescriptor:dd];
    [dd release];
    d->dss[key] = s; [s release];
    return s;
}

static MTLSamplerAddressMode addr(uint32_t a) {
    switch (a) { case 2: return MTLSamplerAddressModeMirrorRepeat; case 3: return MTLSamplerAddressModeClampToEdge; case 4: return MTLSamplerAddressModeClampToBorderColor;
                 case 5: return MTLSamplerAddressModeMirrorClampToEdge; default: return MTLSamplerAddressModeRepeat; }
}
static id<MTLSamplerState> sampler(device *d, const uint32_t *ss, int levels) {
    uint32_t bc = ss[4];
    uint32_t border = (bc >> 24) < 0x80 ? 0 : (bc & 0xffffff) > 0x808080 ? 2 : 1;
    uint32_t maxmip = ss[9] < (uint32_t)levels ? ss[9] : 0;
    uint64_t k = (ss[1] & 7) | (ss[2] & 7) << 3 | (ss[3] & 7) << 6 | (ss[5] & 3) << 9 | (ss[6] & 3) << 11 | (ss[7] & 3) << 13 |
                 (uint64_t)(ss[10] & 31) << 15 | (uint64_t)border << 20 | (uint64_t)(maxmip & 15) << 22;
    NSNumber *key = @(k);
    id<MTLSamplerState> s = d->samplers[key];
    if (s) return s;
    MTLSamplerDescriptor *sd = [MTLSamplerDescriptor new];
    sd.sAddressMode = addr(ss[1]); sd.tAddressMode = addr(ss[2]); sd.rAddressMode = addr(ss[3]);
    sd.magFilter = ss[5] >= 2 ? MTLSamplerMinMagFilterLinear : MTLSamplerMinMagFilterNearest;
    sd.minFilter = ss[6] >= 2 ? MTLSamplerMinMagFilterLinear : MTLSamplerMinMagFilterNearest;
    sd.mipFilter = ss[7] == 0 ? MTLSamplerMipFilterNotMipmapped : ss[7] == 1 ? MTLSamplerMipFilterNearest : MTLSamplerMipFilterLinear;
    if ((ss[6] == 3 || ss[5] == 3) && ss[10] > 1) sd.maxAnisotropy = ss[10] > 16 ? 16 : ss[10];
    sd.borderColor = border == 0 ? MTLSamplerBorderColorTransparentBlack : border == 1 ? MTLSamplerBorderColorOpaqueBlack : MTLSamplerBorderColorOpaqueWhite;
    sd.lodMinClamp = maxmip;
    s = [d->dev newSamplerStateWithDescriptor:sd];
    [sd release];
    d->samplers[key] = s; [s release];
    return s;
}

/* the sampler each slot used last: a slot's state seldom changes between draws */
static id<MTLSamplerState> slot_sampler(device *d, int slot, int levels) {
    static struct { device *d; uint32_t ss[14]; int levels; id<MTLSamplerState> s; } last[20];
    const uint32_t *ss = d->s.samp[slot];
    if (last[slot].d != d || last[slot].levels != levels || memcmp(last[slot].ss, ss, sizeof last[slot].ss)) {
        last[slot].d = d; last[slot].levels = levels; memcpy(last[slot].ss, ss, sizeof last[slot].ss); last[slot].s = sampler(d, ss, levels);
    }
    return last[slot].s;
}

/* What the current encoder already has. A draw usually changes little of it, and setting everything again was most of
   the cost of a draw. The command buffer keeps what was bound alive, so equal pointers are the same object. */
static struct {
    uint64_t serial;
    id pipe, dss, ftex[16], fsmp[16], vtex[4], vsmp[4], vb[31]; uint32_t vboff[31];
    int fixed, defaults;                         /* the state below, and the default input, have been set once */
    uint32_t stencil, cull, fill, clip; float bc[4], bias, slope;
    MTLViewport vp; MTLScissorRect sc; drv_t dv;
    int nvsf, npsf, vint, pint;                  /* how much of each constant copy is bound */
    float vsf[256][4], psf[224][4]; int32_t vsi[16][4], psi[16][4]; uint32_t vsb[16], psb[16];
} on;
static void bind_vb(id<MTLRenderCommandEncoder> e, id<MTLBuffer> b, uint32_t off, int i) {
    if (on.vb[i] == b && on.vboff[i] == off) return;
    if (on.vb[i] == b) [e setVertexBufferOffset:off atIndex:i]; else [e setVertexBuffer:b offset:off atIndex:i];
    on.vb[i] = b; on.vboff[i] = off;
}

/* ---------------- transient data ---------------- */
static uint32_t ring_alloc(device *d, uint32_t size, uint32_t align, void **ptr, id<MTLBuffer> *buf) {
    uint64_t off = ((uint64_t)d->ring_off + align - 1) & ~(uint64_t)(align - 1);
    id<MTLBuffer> page = d->ring[d->ring_idx];
    if (off + size > page.length || off + size > UINT32_MAX) {
        /* A draw is already encoding. Committing here invalidates its encoder.
           Metal commandBuffer retains all previously bound buffers until complete. */
        NSUInteger capacity = MAX(page.length, (NSUInteger)size);
        id<MTLBuffer> next = [d->dev newBufferWithLength:capacity options:MTLResourceStorageModeShared];
        if (!next) { *ptr = NULL; *buf = nil; return 0; }
        d->ring[d->ring_idx] = next;
        [page release];
        page = next;
        off = 0;
    }
    d->ring_off = (uint32_t)(off + size);
    *ptr = (uint8_t *)page.contents + off; *buf = page;
    return off;
}

static void mat_mul(const float *a, const float *b, float *r) {
    for (int i = 0; i < 4; i++) for (int j = 0; j < 4; j++) { float s = 0; for (int k = 0; k < 4; k++) s += a[i * 4 + k] * b[k * 4 + j]; r[i * 4 + j] = s; }
}
static void argb(uint32_t c, float *o) { o[0] = ((c >> 16) & 255) / 255.0f; o[1] = ((c >> 8) & 255) / 255.0f; o[2] = (c & 255) / 255.0f; o[3] = (c >> 24) / 255.0f; }

static uint32_t vcount(uint32_t prim, uint32_t n) {
    switch (prim) { case 1: return n; case 2: return 2 * n; case 3: return n + 1; case 4: return 3 * n; case 5: case 6: return n + 2; default: return 0; }
}
static MTLPrimitiveType mprim(uint32_t prim) {
    switch (prim) { case 1: return MTLPrimitiveTypePoint; case 2: return MTLPrimitiveTypeLine; case 3: return MTLPrimitiveTypeLineStrip; case 5: return MTLPrimitiveTypeTriangleStrip; default: return MTLPrimitiveTypeTriangle; }
}

static uint32_t draw_one(device *d, uint32_t prim, uint32_t count, int indexed, uint32_t base, uint32_t min_index, uint32_t num_verts,
                     uint32_t start, const void *up_vb, uint32_t up_stride, const void *up_ib, uint32_t up_ifmt) {
    (void)min_index; (void)num_verts;
    if (!count || prim < 1 || prim > 6) return D3D_OK;
    extern uint64_t pe2_frame_no(void);
    static long drawlog = -2; if (drawlog == -2) drawlog = getenv("PE2_DRAWLOG_FRAME") ? atol(getenv("PE2_DRAWLOG_FRAME")) : -1;
    static int trd = -1; if (trd < 0) trd = getenv("PE2_TRACE_D3D") != 0;
    make_dummies(d);
    dstate *s = &d->s;
    /* vertex layout */
    elem el[64]; int nel = 0; uint32_t layout_id;
    res *decl = R(s->decl);
    if (decl) { nel = decl->nelem; memcpy(el, decl->elems, 8 * nel); layout_id = decl->decl_id; }
    else { nel = fvf_decl(s->fvf, el); layout_id = 0x80000000u | s->fvf; }
    if (!nel) { static int w; if (!w++) fprintf(stderr, "d3d: draw with no vertex layout\n"); return D3D_OK; }
    res *vs = R(s->vs), *ps = R(s->ps);
    /* POSITIONT vertices are already in screen space. Keep the pixel shader
       and leave the bound state intact for the next draw. */
    for (int i = 0; vs && i < nel; ++i)
        if (el[i].usage == 9 && el[i].index == 0) vs = NULL;
    pkey k; memset(&k, 0, sizeof k);
    k.vs = vs ? vs->sh_id : 0; k.ps = ps ? ps->sh_id : 0; k.layout_id = layout_id;
    uint32_t inst = 1;
    for (int i = 0; i < 16; i++) {
        k.strides[i] = up_vb ? (i == 0 ? up_stride : 0) : s->stream_stride[i];
        uint32_t f = s->stream_freq[i];
        if (!up_vb && (f & 0x80000000u)) k.stepfn[i] = f & 0x3fffffffu;
        if (!up_vb && (f & 0x40000000u) && i == 0) inst = f & 0x3fffffffu;
    }
    if (!inst) inst = 1;
    /* shader keys */
    memset(k.vk.attr_slot, -1, sizeof k.vk.attr_slot);
    int points = prim == 1;
    k.vk.points = k.pk.points = points;
    int nrt = 0; for (int i = 0; i < 4; i++) if (d->rt[i]) { k.rtfmt[i] = (uint32_t)d->rt[i]->parent->tex.pixelFormat; nrt = i + 1; }
    k.vk.num_rt = k.pk.num_rt = nrt;
    res *dsr = d->ds && d->ds->w >= d->rt[0]->w && d->ds->h >= d->rt[0]->h ? d->ds : 0;
    if (dsr) { k.dsfmt = (uint32_t)dsr->fi->mtl; if (dsr->fi->stencil) k.stfmt = (uint32_t)dsr->fi->mtl; }
    /* textures bound for the pixel stage */
    for (int i = 0; i < 16; i++) {
        res *t = R(s->tex[i]);
        if (!t) continue;
        k.pk.samp_kind[i] = t->kind == K_CUBE ? 3 : t->kind == K_VOL ? 4 : 2;
        if (t->fi->depth) k.pk.depth_mask |= 1u << i;
        if (i < 8 && (s->tss[i][24] & 0x100)) k.pk.proj_mask |= 1u << i;
    }
    if (!ps) {                                  /* fixed-function pixel stage */
        ff_key *f = &k.ff;
        f->num_rt = nrt; f->points = points;
        for (int i = 0; i < 8; i++) {
            uint32_t *t = s->tss[i];
            f->st[i].colorop = t[1]; f->st[i].colorarg1 = t[2]; f->st[i].colorarg2 = t[3]; f->st[i].colorarg0 = t[26];
            f->st[i].alphaop = t[4]; f->st[i].alphaarg1 = t[5]; f->st[i].alphaarg2 = t[6]; f->st[i].alphaarg0 = t[27];
            f->st[i].resultarg = t[28]; f->st[i].texindex = t[11] & 7; f->st[i].projected = (t[24] & 0x100) != 0;
            res *tx = R(s->tex[i]);
            f->st[i].samp_kind = tx ? (tx->kind == K_CUBE ? 3 : tx->kind == K_VOL ? 4 : 2) : 2;
            if (t[1] == 1) break;
            if (!tx && (t[2] == 2 || t[3] == 2 || t[5] == 2 || t[6] == 2)) { /* reads a texture that is not bound: reads (0,0,0,1) */ }
            f->nstages = i + 1;
        }
    }
    if (!vs) {
        ff_key *f = &k.ff;
        f->attr_pos = 0; f->attr_diffuse = f->attr_specular = f->attr_normal = -1; memset(f->attr_tex, -1, 8);
        for (int e = 0; e < nel; e++) {
            /* fixed-function inputs use the same fixed slots as shaders (attr_slot_for) */
            if (el[e].usage == 9 && el[e].index == 0) f->fvf_pos = 1;
            else if (el[e].usage == 10 && el[e].index == 0) f->attr_diffuse = 5;
            else if (el[e].usage == 10 && el[e].index == 1) f->attr_specular = 6;
            else if (el[e].usage == 3 && el[e].index == 0) f->attr_normal = 3;
            else if (el[e].usage == 5 && el[e].index < 8) { f->attr_tex[el[e].index] = 10 + el[e].index; f->texdim[el[e].index] = el[e].type + 1; }
        }
        f->lighting = s->rs[137] && f->attr_normal >= 0;
        f->points = points; f->num_rt = nrt;
    }
    uint32_t *rs = s->rs;
    k.blend[0] = rs[27]; k.blend[1] = rs[19]; k.blend[2] = rs[20]; k.blend[3] = rs[171]; k.blend[4] = rs[206];
    k.blend[5] = rs[207]; k.blend[6] = rs[208]; k.blend[7] = rs[209];
    k.blend[8] = (rs[168] & 0xf) | (rs[190] & 0xf) << 4 | (rs[191] & 0xf) << 8 | (rs[192] & 0xf) << 12;
    for (int i = 0; i < 4; i++) if (d->rt[i] && no_alpha(d->rt[i]->parent->fi)) k.blend[8] &= ~(8u << 4 * i);
    k.blend[9] = points;
    @autoreleasepool {
        begin_pass(d);
        int later = 0;
#ifdef DAISY_IOS_D3D9
        later = may_skip(d, dsr, pe2_frame_no() + 1);
#endif
        id<MTLRenderPipelineState> p = pipeline(d, &k, el, nel, vs, ps, later);
        if (trd) fprintf(stderr, "d3d: draw prim %u count %u fvf %#x vs %u ps %u pipeline %s rt %ux%u\n", prim, count, s->fvf, k.vs, k.ps, p ? "ok" : "NONE", d->rt[0] ? d->rt[0]->w : 0, d->rt[0] ? d->rt[0]->h : 0);
        if (!p) return D3D_OK;
        id<MTLRenderCommandEncoder> e = d->enc;
        if (on.serial != d->enc_serial) { memset(&on, 0, sizeof on); on.serial = d->enc_serial; }
        int first = !on.fixed;
        if (on.pipe != p) { [e setRenderPipelineState:p]; on.pipe = p; }
        if (d3d_time_draw) d3d_time_draw(ps ? fnv64(ps->code, 4 * ps->ncode) : 0, count * inst, rs[27] != 0);
        static int nodepth = -1; if (nodepth < 0) nodepth = getenv("PE2_NODEPTH") != 0;
        id<MTLDepthStencilState> ds = dsstate(d, dsr != 0 && !nodepth, dsr && dsr->fi->stencil && !nodepth);
        if (on.dss != ds) { [e setDepthStencilState:ds]; on.dss = ds; }
        if (first || on.stencil != (rs[57] & 0xff)) { on.stencil = rs[57] & 0xff; [e setStencilReferenceValue:on.stencil]; }
        float bc[4]; argb(rs[193], bc);
        if (first || memcmp(on.bc, bc, sizeof bc)) { memcpy(on.bc, bc, sizeof bc); [e setBlendColorRed:bc[0] green:bc[1] blue:bc[2] alpha:bc[3]]; }
        if (first) [e setFrontFacingWinding:MTLWindingClockwise];
        if (first || on.cull != rs[22]) { on.cull = rs[22]; [e setCullMode:rs[22] == 2 ? MTLCullModeFront : rs[22] == 3 ? MTLCullModeBack : MTLCullModeNone]; }
        if (first || on.fill != rs[8]) { on.fill = rs[8]; [e setTriangleFillMode:rs[8] == 2 ? MTLTriangleFillModeLines : MTLTriangleFillModeFill]; }
        /* D3DRS_CLIPPING off: D3D9 hardware still rasterizes geometry whose depth leaves [0,1]; Metal would clip it */
        if (first || on.clip != rs[136]) { on.clip = rs[136]; [e setDepthClipMode:rs[136] ? MTLDepthClipModeClip : MTLDepthClipModeClamp]; }
        if (drawlog >= 0 && pe2_frame_no() == (uint64_t)drawlog) fprintf(stderr, "clip: rs136 %u\n", rs[136]);
        float bias = f_of(rs[195]), slope = f_of(rs[175]);
        bias *= dsr && dsr->fi->mtl == MTLPixelFormatDepth16Unorm ? 65535.0f : 16777215.0f;
        if (first || on.bias != bias || on.slope != slope) { on.bias = bias; on.slope = slope; [e setDepthBias:bias slopeScale:slope clamp:0]; }
        on.fixed = 1;
        uint32_t rtw = d->rt[0]->w, rth = d->rt[0]->h;
        uint32_t vx = s->vp[0], vy = s->vp[1], vw = s->vp[2], vh = s->vp[3];
        if (vx >= rtw) vx = 0; if (vy >= rth) vy = 0;
        if (vx + vw > rtw) vw = rtw - vx; if (vy + vh > rth) vh = rth - vy;
        if (!vw || !vh) return D3D_OK;
        MTLViewport vp = {vx, vy, vw, vh, s->vpz[0], s->vpz[1]};
        if (memcmp(&on.vp, &vp, sizeof vp)) { on.vp = vp; [e setViewport:vp]; }   /* no width yet: never equal */
        MTLScissorRect sc = {0, 0, rtw, rth};
        if (rs[174]) {
            int32_t x0 = s->scissor[0] < 0 ? 0 : s->scissor[0], y0 = s->scissor[1] < 0 ? 0 : s->scissor[1];
            int32_t x1 = s->scissor[2] > (int32_t)rtw ? (int32_t)rtw : s->scissor[2], y1 = s->scissor[3] > (int32_t)rth ? (int32_t)rth : s->scissor[3];
            if (x1 <= x0 || y1 <= y0) return D3D_OK;
            sc = (MTLScissorRect){(NSUInteger)x0, (NSUInteger)y0, (NSUInteger)(x1 - x0), (NSUInteger)(y1 - y0)};
        }
        if (memcmp(&on.sc, &sc, sizeof sc)) { on.sc = sc; [e setScissorRect:sc]; }
        /* driver constants */
        drv_t dv; memset(&dv, 0, sizeof dv);
        dv.pixofs[0] = 1.0f / vw; dv.pixofs[1] = -1.0f / vh;
        argb(rs[34], dv.fogcolor);
        dv.fogparams[0] = f_of(rs[36]); dv.fogparams[1] = f_of(rs[37]); dv.fogparams[2] = f_of(rs[38]);
        static int nofog = -1; if (nofog < 0) nofog = getenv("PE2_NOFOG") != 0;
        if (rs[28] && drawlog >= 0 && pe2_frame_no() == (uint64_t)drawlog) fprintf(stderr, "fog: table %u vertex %u start %g end %g density %g color %#x range %u proj33 %g\n", rs[35], rs[140], f_of(rs[36]), f_of(rs[37]), f_of(rs[38]), rs[34], rs[48], s->xf[3][15]);
        if (rs[28] && !nofog) {
            uint32_t tm = rs[35], vm = rs[140];
            if (tm) dv.fogparams[3] = tm == 3 ? 2 : tm == 1 ? 3 : 4;
            else if (vs && (!ps || ps->info.major < 3)) dv.fogparams[3] = 1;
            else if (vm) dv.fogparams[3] = vm == 3 ? 2 : vm == 1 ? 3 : 4;
            else dv.fogparams[3] = 1;
        }
        static int noat = -1; if (noat < 0) noat = getenv("PE2_NOATEST") != 0;
        dv.alphatest[0] = rs[15] && !noat ? (float)rs[25] : 8.0f;
        if (drawlog >= 0 && pe2_frame_no() == (uint64_t)drawlog && rs[15]) fprintf(stderr, "atest: func %u ref %u\n", rs[25], rs[24]); dv.alphatest[1] = (rs[24] & 0xff) / 255.0f; dv.alphatest[2] = rs[194] ? 1.0f : 0.0f;
        memcpy(dv.clip, s->clip, sizeof dv.clip);
        dv.misc[0] = rs[152] & 0x3f;
        for (int i = 0; i < 16; i++) if (s->samp[i][11]) dv.misc[1] |= 1u << i;
        dv.misc[2] = s->xf[3][15] != 1.0f;
        for (int i = 0; i < 8; i++) if (s->tss[i][24] & 0xff) dv.misc[3] |= 1u << i;
        for (int i = 0; i < 16; i++) dv.lodbias[i / 4][i % 4] = f_of(s->samp[i][8]);
        for (int i = 0; i < 8; i++) {
            dv.bumpmat[i][0] = f_of(s->tss[i][7]); dv.bumpmat[i][1] = f_of(s->tss[i][8]); dv.bumpmat[i][2] = f_of(s->tss[i][9]); dv.bumpmat[i][3] = f_of(s->tss[i][10]);
            dv.bumpmat[8 + i][0] = f_of(s->tss[i][22]); dv.bumpmat[8 + i][1] = f_of(s->tss[i][23]);
        }
        dv.ffmisc[0] = f_of(rs[154]); dv.ffmisc[1] = rs[29] ? 1.0f : 0.0f;
        if (memcmp(&on.dv, &dv, sizeof dv)) {           /* pixofs is never 0, so the first draw differs */
            on.dv = dv; [e setVertexBytes:&dv length:sizeof dv atIndex:3]; [e setFragmentBytes:&dv length:sizeof dv atIndex:3];
        }
        /* constants */
        if (vs) {
            int n = vs->info.nconst;                    /* only what this shader can read */
            if (n > on.nvsf || memcmp(on.vsf, s->vsf, 16 * n)) { memcpy(on.vsf, s->vsf, 16 * n); on.nvsf = n; [e setVertexBytes:s->vsf length:16 * n atIndex:0]; }
            if (!on.vint || memcmp(on.vsi, s->vsi, sizeof on.vsi) || memcmp(on.vsb, s->vsb, sizeof on.vsb)) {
                memcpy(on.vsi, s->vsi, sizeof on.vsi); memcpy(on.vsb, s->vsb, sizeof on.vsb); on.vint = 1;
                [e setVertexBytes:s->vsi length:sizeof s->vsi atIndex:1]; [e setVertexBytes:s->vsb length:sizeof s->vsb atIndex:2];
            }
        } else {
            float C[64][4]; memset(C, 0, sizeof C);
            float wv[16], wvp[16]; mat_mul(s->xf[256], s->xf[2], wv); mat_mul(wv, s->xf[3], wvp);
            for (int j = 0; j < 4; j++) for (int i = 0; i < 4; i++) C[j][i] = wvp[i * 4 + j];
            for (int j = 0; j < 4; j++) for (int i = 0; i < 4; i++) C[4 + j][i] = wv[i * 4 + j];
            C[8][0] = s->vp[0]; C[8][1] = s->vp[1]; C[8][2] = s->vp[2]; C[8][3] = s->vp[3];
            memcpy(C[10], s->material, 16); argb(rs[139], C[11]); argb(rs[60], C[12]);
            for (int st = 0; st < 8; st++) { const float *m = s->xf[16 + st]; for (int j = 0; j < 4; j++) for (int i = 0; i < 4; i++) C[16 + 4 * st + j][i] = m[i * 4 + j]; }
            [e setVertexBytes:C length:sizeof C atIndex:0];
            [e setFragmentBytes:C length:sizeof C atIndex:0];
            on.nvsf = on.npsf = 0;
        }
        if (ps) {
            int n = ps->info.nconst < 224 ? ps->info.nconst : 224;
            if (n > on.npsf || memcmp(on.psf, s->psf, 16 * n)) { memcpy(on.psf, s->psf, 16 * n); on.npsf = n; [e setFragmentBytes:s->psf length:16 * n atIndex:0]; }
            if (!on.pint || memcmp(on.psi, s->psi, sizeof on.psi) || memcmp(on.psb, s->psb, sizeof on.psb)) {
                memcpy(on.psi, s->psi, sizeof on.psi); memcpy(on.psb, s->psb, sizeof on.psb); on.pint = 1;
                [e setFragmentBytes:s->psi length:sizeof s->psi atIndex:1]; [e setFragmentBytes:s->psb length:sizeof s->psb atIndex:2];
            }
        }
        /* textures and samplers */
        uint32_t want = ps ? ps->info.samp_used : 0;
        if (!ps) for (int i = 0; i < k.ff.nstages; i++) want |= 1u << i;
        for (int i = 0; i < 16; i++) if (want >> i & 1) {
            res *t = R(s->tex[i]);
            int kind = ps && ps->info.samp_type[i] ? ps->info.samp_type[i] : k.pk.samp_kind[i] ? k.pk.samp_kind[i] : 2;
            if (!ps) kind = k.ff.st[i].samp_kind ? k.ff.st[i].samp_kind : 2;
            int tk = t ? (t->kind == K_CUBE ? 3 : t->kind == K_VOL ? 4 : 2) : 0;
            id<MTLTexture> tx;
            if (t && tk == kind) tx = t->fi->depth ? t->tex : t->view;
            else tx = (k.pk.depth_mask >> i & 1) ? g_dummy[1] : !ps && !t && kind == 2 ? g_white : g_dummy[kind];
            if (!(t && tk == kind) && drawlog >= 0 && pe2_frame_no() == (uint64_t)drawlog)
                fprintf(stderr, "texmiss: ps %u(%d.%d) s%d wants kind %d, bound %s kind %d fmt %#x\n", ps ? ps->sh_id : 0, ps ? ps->info.major : 0, ps ? ps->info.minor : 0, i, kind, t ? "tex" : "nothing", tk, t ? t->fmt : 0);
            if (on.ftex[i] != tx) { on.ftex[i] = tx; [e setFragmentTexture:tx atIndex:i]; }
            id<MTLSamplerState> sm = k.pk.depth_mask >> i & 1 ? g_cmp_sampler : slot_sampler(d, i, t ? t->levels : 1);
            if (on.fsmp[i] != sm) { on.fsmp[i] = sm; [e setFragmentSamplerState:sm atIndex:i]; }
        }
        if (vs) for (int i = 0; i < 4; i++) if (vs->info.samp_used >> i & 1) {
            res *t = R(s->tex[16 + i]);
            id<MTLTexture> tx = t && t->kind == K_TEX ? t->view : g_dummy[2]; id<MTLSamplerState> sm = slot_sampler(d, 16 + i, t ? t->levels : 1);
            if (on.vtex[i] != tx) { on.vtex[i] = tx; [e setVertexTexture:tx atIndex:i]; }
            if (on.vsmp[i] != sm) { on.vsmp[i] = sm; [e setVertexSamplerState:sm atIndex:i]; }
        }
        static const float def_attr[4] = {0, 0, 0, 1};      /* D3D reads (0,0,0,1) for inputs a layout lacks */
        if (!on.defaults) { on.defaults = 1; [e setVertexBytes:def_attr length:16 atIndex:ATTR_DEFAULT_BUFFER]; }
        /* vertex streams */
        uint32_t nv = vcount(prim, count);
        if (up_vb) {
            uint32_t span = indexed ? (min_index + num_verts) * up_stride : nv * up_stride;
            void *dst; id<MTLBuffer> rb; uint32_t off = ring_alloc(d, span ? span : 4, 16, &dst, &rb);
            if (!dst) return D3D_OK;
            memcpy(dst, up_vb, span);
            bind_vb(e, rb, off, 16);
        } else {
            uint32_t used = 0; for (int x = 0; x < nel; x++) used |= 1u << (el[x].stream & 31);
            for (int i = 0; i < 15; i++) {              /* 16 + 15 is past Metal's last buffer */
                if (!(used >> i & 1)) continue;
                res *b = R(s->stream[i]);
                if (!b || !b->bk) { bind_vb(e, g_dev->ring[0], 0, 16 + i); continue; }
                b->bk->last_use = d->submit;
                bind_vb(e, b->bk->buf, s->stream_off[i], 16 + i);
            }
        }
        d->draws++;
        /* PE2_SKIP_TEX=WxH: drop draws whose texture 0 has that size (diagnostic: which draws make an artifact) */
        static const char *skiptex, *logtex; static int asked; if (!asked) { asked = 1; skiptex = getenv("PE2_SKIP_TEX"); logtex = getenv("PE2_DRAWLOG_TEX"); }
        if (skiptex && R(s->tex[0])) { char sz[32]; snprintf(sz, sizeof sz, "%ux%u", R(s->tex[0])->w, R(s->tex[0])->h); if (!strcmp(sz, skiptex)) return D3D_OK; }
        /* PE2_DRAWLOG_TEX=WxH: log the first 3 draws whose texture 0 has that size, whatever the frame */
        static int texlog_left = 3; int texlog = 0;
        if (logtex && texlog_left > 0 && R(s->tex[0])) { char sz[32]; snprintf(sz, sizeof sz, "%ux%u", R(s->tex[0])->w, R(s->tex[0])->h); if (!strcmp(sz, logtex)) { texlog = 1; texlog_left--; } }
        if (texlog || (drawlog >= 0 && pe2_frame_no() == (uint64_t)drawlog)) {
            fprintf(stderr, "draw %llu: vs %u ps %u(%d.%d) prim %u n %u idx %d up %d | rt0 %ux%u fmt %#x ds %s | blend %u %u/%u zen %u zw %u zf %u cull %u at %u/%u fog %u | vp %u,%u %ux%u | tex",
                    d->draws, k.vs, k.ps, ps ? ps->info.major : 0, ps ? ps->info.minor : 0, prim, count, indexed, up_vb != 0,
                    d->rt[0]->w, d->rt[0]->h, d->rt[0]->fmt, dsr ? "yes" : "no", rs[27], rs[19], rs[20], rs[7], rs[14], rs[23], rs[22], rs[15], rs[24], rs[28],
                    vx, vy, vw, vh);
            for (int i = 0; i < 8; i++) { res *t = R(s->tex[i]); if (t) fprintf(stderr, " %d:%ux%u/%#x%s", i, t->w, t->h, t->fmt, t->fi->depth ? "D" : ""); }
            if (texlog) { res *t = R(s->tex[0]); fprintf(stderr, " | levels %u pool %u usage %#x dirty %u", t->levels, t->pool, t->usage, t->gpu_dirty);
                for (uint32_t l = 0; l < t->levels && l < 12; l++) { uint8_t *sh = t->shadow[l]; uint32_t nz = 0, n = sh ? t->pitch[l] * 4 : 0; for (uint32_t q = 0; q < n; q++) nz += sh[q] != 0; fprintf(stderr, " L%u:%s%u", l, sh ? "" : "none/", nz); } }
            if (!ps) fprintf(stderr, " | ff c0 %u/%u/%u a0 %u", s->tss[0][1], s->tss[0][2], s->tss[0][3], s->tss[0][4]);
            fprintf(stderr, " | %s", d->rt[0] == d->bb ? "BB" : "offscreen");
            if (vs) fprintf(stderr, " | vsname vs_%016llx", fnv64(vs->code, 4 * vs->ncode));
            if (ps) fprintf(stderr, " psname ps_%016llx", fnv64(ps->code, 4 * ps->ncode));
            fprintf(stderr, " | st %u ops %u/%u/%u fn %u ref %u mask %#x wm %#x dsfmt %u atest %u/%u/%u", rs[52], rs[53], rs[54], rs[55], rs[56], rs[57], rs[58], rs[59], dsr ? dsr->fmt : 0, rs[15], rs[25], rs[24]);
            fprintf(stderr, " | sc %u [%d,%d,%d,%d] cwm %#x srgb %u", rs[174], s->scissor[0], s->scissor[1], s->scissor[2], s->scissor[3], rs[168], rs[194]);
            fprintf(stderr, " | c4 %.3g %.3g %.3g %.3g", s->vsf[4][0], s->vsf[4][1], s->vsf[4][2], s->vsf[4][3]);
            for (int ci = 5; ci <= 10; ci++) fprintf(stderr, " c%d %.3g %.3g %.3g %.3g", ci, s->vsf[ci][0], s->vsf[ci][1], s->vsf[ci][2], s->vsf[ci][3]);
            { res *vb0 = R(s->stream[0]); if (vb0 && !up_vb && s->stream_stride[0] == 16) { int16_t *sh = (int16_t *)(vb0->bk->mem + s->stream_off[0] + base * 16); uint8_t *ub = (uint8_t *)sh; fprintf(stderr, " | raw %d %d %d %d col %02x%02x%02x%02x tc %d %d", sh[0], sh[1], sh[2], sh[3], ub[8], ub[9], ub[10], ub[11], sh[6], sh[7]); } }
            /* first vertex of stream 0 as floats, and the declaration */
            res *vb = R(s->stream[0]);
            if (vb && !up_vb) { float *v = (float *)(vb->bk->mem + s->stream_off[0] + (indexed ? base : base) * s->stream_stride[0]); fprintf(stderr, " | v0 %.4g %.4g %.4g %.4g stride %u", v[0], v[1], v[2], v[3], s->stream_stride[0]); }
            for (int x = 0; x < nel; x++) fprintf(stderr, " [s%u o%u t%u u%u.%u]", el[x].stream, el[x].offset, el[x].type, el[x].usage, el[x].index);
            fprintf(stderr, "\n");
        }
        MTLPrimitiveType mp = mprim(prim);
        if (prim == 6) {
            /* triangle fans become lists */
            uint32_t tris = count, *idx; id<MTLBuffer> rb; uint32_t off = ring_alloc(d, tris * 12, 4, (void **)&idx, &rb);
            if (!idx) return D3D_OK;
            const uint8_t *src = 0; int i16 = 1;
            if (indexed) {
                if (up_ib) { src = up_ib; i16 = up_ifmt == 101; }
                else { res *ib = R(s->indices); if (!ib || !ib->bk) return D3D_OK; src = ib->bk->mem; i16 = ib->fmt == 101; src += start * (i16 ? 2 : 4); }
            }
            for (uint32_t t = 0; t < tris; t++) {
                uint32_t v[3] = {0, t + 1, t + 2};
                for (int c = 0; c < 3; c++) {
                    uint32_t ix = indexed ? (i16 ? ((const uint16_t *)src)[v[c]] : ((const uint32_t *)src)[v[c]]) : base + v[c];
                    idx[t * 3 + c] = ix;
                }
            }
            [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:tris * 3 indexType:MTLIndexTypeUInt32 indexBuffer:rb indexBufferOffset:off
                       instanceCount:inst baseVertex:indexed && !up_ib ? (int32_t)base : 0 baseInstance:0];
            return D3D_OK;
        }
        if (!indexed) {
            [e drawPrimitives:mp vertexStart:up_vb ? 0 : base vertexCount:nv instanceCount:inst];
            return D3D_OK;
        }
        id<MTLBuffer> ibuf; uint32_t ioff; int i16;
        if (up_ib) {
            i16 = up_ifmt == 101; void *dst; ioff = ring_alloc(d, nv * (i16 ? 2 : 4), 4, &dst, &ibuf); if (!dst) return D3D_OK; memcpy(dst, up_ib, nv * (i16 ? 2 : 4));
        } else {
            res *ib = R(s->indices); if (!ib || !ib->bk) return D3D_OK;
            i16 = ib->fmt == 101; ib->bk->last_use = d->submit;
            if (((uint64_t)start + nv) * (i16 ? 2 : 4) > ib->size) return D3D_OK;
#if defined(DAISY_IOS_D3D9) && TARGET_OS_SIMULATOR
            /* The simulator needs a contiguous index range with the signed base already applied. */
            if (nv > UINT32_MAX / 4) return D3D_OK;
            uint32_t *dst;
            ioff = ring_alloc(d, nv * 4, 16, (void **)&dst, &ibuf);
            if (!dst) return D3D_OK;
            for (uint32_t i = 0; i < nv; ++i)
                dst[i] = (uint32_t)base + (i16 ? ((uint16_t *)ib->bk->mem)[start+i] : ((uint32_t *)ib->bk->mem)[start+i]);
            base = 0;
            i16 = 0;
#else
            ibuf = ib->bk->buf; ioff = start * (i16 ? 2 : 4);
            if (ioff & 3) { void *dst; ioff = ring_alloc(d, nv * 2, 4, &dst, &ibuf); if (!dst) return D3D_OK; memcpy(dst, ib->bk->mem + start * 2, nv * 2); }
#endif
        }
        [e drawIndexedPrimitives:mp indexCount:nv indexType:i16 ? MTLIndexTypeUInt16 : MTLIndexTypeUInt32 indexBuffer:ibuf indexBufferOffset:ioff
                   instanceCount:inst baseVertex:up_ib ? 0 : (int32_t)base baseInstance:0];   /* D3D's base is signed */
    }
    return D3D_OK;
}
uint32_t draw_common(device *d, uint32_t prim, uint32_t count, int indexed, uint32_t base, uint32_t min_index, uint32_t num_verts,
                     uint32_t start, const void *up_vb, uint32_t up_stride, const void *up_ib, uint32_t up_ifmt) {
    double t0 = CACurrentMediaTime(), made = d->t_shader + d->t_pipe;
    uint32_t r = draw_one(d, prim, count, indexed, base, min_index, num_verts, start, up_vb, up_stride, up_ib, up_ifmt);
    d->t_draw += CACurrentMediaTime() - t0 - (d->t_shader + d->t_pipe - made);
    return r;
}

COM(IDirect3DDevice9, DrawPrimitive, 4) { return draw_common(g_dev, a[1], a[3], 0, a[2], 0, 0, 0, 0, 0, 0, 0); }
COM(IDirect3DDevice9, DrawIndexedPrimitive, 7) { return draw_common(g_dev, a[1], a[6], 1, a[2], a[3], a[4], a[5], 0, 0, 0, 0); }
COM(IDirect3DDevice9, DrawPrimitiveUP, 5) { return draw_common(g_dev, a[1], a[2], 0, 0, 0, 0, 0, P(a[3]), a[4], 0, 0); }
COM(IDirect3DDevice9, DrawIndexedPrimitiveUP, 9) {
    /* DrawIndexedPrimitiveUP(type, MinVertexIndex, NumVertices, PrimitiveCount, pIndexData, IndexDataFormat, pVertexData, Stride) */
    return draw_common(g_dev, a[1], a[4], 1, 0, a[2], a[3], 0, P(a[7]), a[8], P(a[5]), a[6]);
}
