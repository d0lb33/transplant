/* Rewrites one Direct3D 10/11 shader (DXBC, shader models 4 and 5) as Metal source plus a list of what binds where, inside
   the app: iOS compiles Metal source while an app runs, so a game's shaders need not all be known when it is built.
   This is pe2mac/dxbc.py in C, and tests/ios/test_dxbc.py holds the two to the same text. Change them together.
   Values are kept as raw 32-bit words (uint4), as in the original; anything not handled ends the conversion with its name. */
#include "dxbc.h"
#include <TargetConditionals.h>
#if TARGET_OS_IOS || defined(DAISY_DXBC_TOOL)   /* an app for the Mac runs a helper instead (tools/dxone.py) */
#include <setjmp.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static const char *const ops[] = {
    "add", "and", "break", "breakc", "call", "callc", "case", "continue", "continuec", "cut", "default", "deriv_rtx", "deriv_rty", "discard", "div",
    "dp2", "dp3", "dp4", "else", "emit", "emit_then_cut", "endif", "endloop", "endswitch", "eq", "exp", "frc", "ftoi", "ftou", "ge", "iadd", "if",
    "ieq", "ige", "ilt", "imad", "imax", "imin", "imul", "ine", "ineg", "ishl", "ishr", "itof", "label", "ld", "ld_ms", "log", "loop", "lt", "mad",
    "min", "max", "customdata", "mov", "movc", "mul", "ne", "nop", "not", "or", "resinfo", "ret", "retc", "round_ne", "round_ni", "round_pi",
    "round_z", "rsq", "sample", "sample_c", "sample_c_lz", "sample_l", "sample_d", "sample_b", "sqrt", "switch", "sincos", "udiv", "ult", "uge",
    "umul", "umad", "umax", "umin", "ushr", "utof", "xor", "dcl_resource", "dcl_constantbuffer", "dcl_sampler", "dcl_indexRange",
    "dcl_outputtopology", "dcl_inputprimitive", "dcl_maxout", "dcl_input", "dcl_input_sgv", "dcl_input_siv", "dcl_input_ps", "dcl_input_ps_sgv",
    "dcl_input_ps_siv", "dcl_output", "dcl_output_sgv", "dcl_output_siv", "dcl_temps", "dcl_indexableTemp", "dcl_globalFlags", "reserved0", "lod",
    "gather4", "samplepos", "sampleinfo", "reserved1", "hs_decls", "hs_control_point_phase", "hs_fork_phase", "hs_join_phase", "emit_stream",
    "cut_stream", "emit_then_cut_stream", "interface_call", "bufinfo", "deriv_rtx_coarse", "deriv_rtx_fine", "deriv_rty_coarse", "deriv_rty_fine",
    "gather4_c", "gather4_po", "gather4_po_c", "rcp", "f32tof16", "f16tof32", "uaddc", "usubb", "countbits", "firstbit_hi", "firstbit_lo",
    "firstbit_shi", "ubfe", "ibfe", "bfi", "bfrev", "swapc", "dcl_stream", "dcl_function_body", "dcl_function_table", "dcl_interface",
    "dcl_input_control_point_count", "dcl_output_control_point_count", "dcl_tessellator_domain", "dcl_tessellator_partitioning",
    "dcl_tessellator_output_primitive", "dcl_hs_max_tessfactor", "dcl_hs_fork_phase_instance_count", "dcl_hs_join_phase_instance_count",
    "dcl_thread_group", "dcl_uav_typed", "dcl_uav_raw", "dcl_uav_structured", "dcl_tgsm_raw", "dcl_tgsm_structured", "dcl_resource_raw",
    "dcl_resource_structured", "ld_uav_typed", "store_uav_typed", "ld_raw", "store_raw", "ld_structured", "store_structured", "atomic_and",
    "atomic_or", "atomic_xor", "atomic_cmp_store", "atomic_iadd", "atomic_imax", "atomic_imin", "atomic_umax", "atomic_umin", "imm_atomic_alloc",
    "imm_atomic_consume", "imm_atomic_iadd", "imm_atomic_and", "imm_atomic_or", "imm_atomic_xor", "imm_atomic_exch", "imm_atomic_cmp_exch",
    "imm_atomic_imax", "imm_atomic_imin", "imm_atomic_umax", "imm_atomic_umin", "sync",
};
static const char HELP[] =
    "#include <metal_stdlib>\n"
    "using namespace metal;\n"
    "template<typename T> static inline T d_sat(T x) { return fmin(fmax(x, T(0)), T(1)); }\n"
    "static inline int d_ftoi1(float x) { return isnan(x) ? 0 : x <= -2147483648.0f ? int(0x80000000) : x >= 2147483648.0f ? 0x7fffffff : int(x); }\n"
    "static inline uint d_ftou1(float x) { return !(x > 0) ? 0u : x >= 4294967296.0f ? 0xffffffffu : uint(x); }\n"
    "static inline uint d_ftoi(float x) { return as_type<uint>(d_ftoi1(x)); }\n"
    "static inline uint2 d_ftoi(float2 x) { return uint2(d_ftoi(x.x), d_ftoi(x.y)); }\n"
    "static inline uint3 d_ftoi(float3 x) { return uint3(d_ftoi(x.x), d_ftoi(x.y), d_ftoi(x.z)); }\n"
    "static inline uint4 d_ftoi(float4 x) { return uint4(d_ftoi(x.xy), d_ftoi(x.zw)); }\n"
    "static inline uint d_ftou(float x) { return d_ftou1(x); }\n"
    "static inline uint2 d_ftou(float2 x) { return uint2(d_ftou1(x.x), d_ftou1(x.y)); }\n"
    "static inline uint3 d_ftou(float3 x) { return uint3(d_ftou1(x.x), d_ftou1(x.y), d_ftou1(x.z)); }\n"
    "static inline uint4 d_ftou(float4 x) { return uint4(d_ftou(x.xy), d_ftou(x.zw)); }\n"
    "static inline uint d_div(uint a, uint b) { return b ? a / b : ~0u; }\n"
    "static inline uint d_mod(uint a, uint b) { return b ? a % b : ~0u; }\n"
    "static inline uint d_fbh(uint x) { return x ? clz(x) : ~0u; }\n"
    "static inline uint d_fbl(uint x) { return x ? ctz(x) : ~0u; }\n"
    "static inline uint d_fbs(uint x) { return d_fbh(int(x) < 0 ? ~x : x); }\n"
    "static inline uint d_ubfe(uint w, uint o, uint v) { w &= 31; o &= 31; return w == 0 ? 0 : w + o < 32 ? (v << (32 - w - o)) >> (32 - w) : v >> o; }\n"
    "static inline uint d_ibfe(uint w, uint o, uint v) { w &= 31; o &= 31; return w == 0 ? 0 : w + o < 32 ? uint(int(v << (32 - w - o)) >> (32 - w)) : uint(int(v) >> o); }\n"
    "static inline uint d_bfi(uint w, uint o, uint a, uint b) { w &= 31; o &= 31; uint m = ((1u << w) - 1) << o; return ((a << o) & m) | (b & ~m); }\n"
    "static inline float d_f16(uint x) { return as_type<half2>(x & 0xffff).x; }\n"
    "static inline uint d_t16(float x) { return as_type<uint>(half2(half(x), 0)); }\n";
/* what the three programs of a tessellated draw share: see dxbc.py and d3d11_tess.h */
static const char TESS[] =
    "struct d_tess {\n"
    "    uint patches, insts, verts, n, unique, isize, first; int base; uint finst, nv, nh, m, nc, through, ilen, capi;\n"
    "    device const uint *vb[16]; device const uint *ib; ulong pad; uint vlen[16], vstride[16]; uint4 at[32];\n"
    "};\n"
    "static inline uint d_index(constant d_tess &T, uint j) { j += T.first; if (j >= T.ilen) return 0; uint w = T.ib[T.isize == 2 ? j >> 1 : j]; return T.isize == 2 ? w >> 16 * (j & 1) & 0xffff : w; }\n"
    "static inline uint d_point(constant d_tess &T, uint pid, uint k) { uint i = pid / T.patches, j = (pid % T.patches) * T.n + min(k, T.n - 1); if (T.unique) j = min(d_index(T, j), T.verts - 1); return (i * T.verts + j) * T.nv; }\n"
    "static inline uint d_word(constant d_tess &T, uint s, uint a, uint size) { return a + size > T.vlen[s] || a + size < a ? 0 : T.vb[s][a >> 2] >> 8 * (a & 3); }\n"
    "static inline uint4 d_attr(constant d_tess &T, uint r, uint vertex_, uint inst, uint one) {\n"
    "    uint4 t = T.at[r]; uint s = t.x, f = t.z; if (!f) return uint4(0, 0, 0, one);\n"
    "    uint a = t.y + T.vstride[s] * (t.w == 0 ? vertex_ : t.w == ~0u ? T.finst : T.finst + inst / t.w); float4 v;\n"
    "    switch (f) {\n"
    "    case 2: case 3: case 4: return uint4(d_word(T, s, a, 4), d_word(T, s, a + 4, 4), d_word(T, s, a + 8, 4), d_word(T, s, a + 12, 4));\n"
    "    case 6: case 7: case 8: return uint4(d_word(T, s, a, 4), d_word(T, s, a + 4, 4), d_word(T, s, a + 8, 4), one);\n"
    "    case 16: case 17: case 18: return uint4(d_word(T, s, a, 4), d_word(T, s, a + 4, 4), 0, one);\n"
    "    case 41: case 42: case 43: return uint4(d_word(T, s, a, 4), 0, 0, one);\n"
    "    case 10: v = float4(float2(as_type<half2>(d_word(T, s, a, 4))), float2(as_type<half2>(d_word(T, s, a + 4, 4)))); break;\n"
    "    case 11: v = float4(unpack_unorm2x16_to_float(d_word(T, s, a, 4)), unpack_unorm2x16_to_float(d_word(T, s, a + 4, 4))); break;\n"
    "    case 13: v = float4(unpack_snorm2x16_to_float(d_word(T, s, a, 4)), unpack_snorm2x16_to_float(d_word(T, s, a + 4, 4))); break;\n"
    "    case 12: return uint4(uint2(as_type<ushort2>(d_word(T, s, a, 4))), uint2(as_type<ushort2>(d_word(T, s, a + 4, 4))));\n"
    "    case 14: return uint4(int4(int2(as_type<short2>(d_word(T, s, a, 4))), int2(as_type<short2>(d_word(T, s, a + 4, 4)))));\n"
    "    case 24: v = unpack_unorm10a2_to_float(d_word(T, s, a, 4)); break;\n"
    "    case 28: v = unpack_unorm4x8_to_float(d_word(T, s, a, 4)); break;\n"
    "    case 87: v = unpack_unorm4x8_to_float(d_word(T, s, a, 4)).zyxw; break;\n"
    "    case 31: v = unpack_snorm4x8_to_float(d_word(T, s, a, 4)); break;\n"
    "    case 30: return uint4(as_type<uchar4>(d_word(T, s, a, 4)));\n"
    "    case 32: return uint4(int4(as_type<char4>(d_word(T, s, a, 4))));\n"
    "    case 34: v = float4(float2(as_type<half2>(d_word(T, s, a, 4))), 0, 1); break;\n"
    "    case 35: v = float4(unpack_unorm2x16_to_float(d_word(T, s, a, 4)), 0, 1); break;\n"
    "    case 37: v = float4(unpack_snorm2x16_to_float(d_word(T, s, a, 4)), 0, 1); break;\n"
    "    case 36: return uint4(uint2(as_type<ushort2>(d_word(T, s, a, 4))), 0, 1);\n"
    "    case 38: return uint4(uint2(int2(as_type<short2>(d_word(T, s, a, 4)))), 0, 1);\n"
    "    case 49: v = float4(unpack_unorm4x8_to_float(d_word(T, s, a, 2)).xy, 0, 1); break;\n"
    "    case 50: return uint4(uint2(as_type<uchar4>(d_word(T, s, a, 2)).xy), 0, 1);\n"
    "    case 54: v = float4(float(as_type<half2>(d_word(T, s, a, 2)).x), 0, 0, 1); break;\n"
    "    case 56: v = float4(unpack_unorm2x16_to_float(d_word(T, s, a, 2)).x, 0, 0, 1); break;\n"
    "    case 57: return uint4(d_word(T, s, a, 2) & 0xffff, 0, 0, 1);\n"
    "    case 61: v = float4(unpack_unorm4x8_to_float(d_word(T, s, a, 1)).x, 0, 0, 1); break;\n"
    "    case 62: return uint4(d_word(T, s, a, 1) & 0xff, 0, 0, 1);\n"
    "    default: return uint4(0, 0, 0, one);\n"
    "    }\n"
    "    return as_type<uint4>(v);\n"
    "}\n";
enum { TEMP, INPUT, OUTPUT, XTEMP, IMM, IMM64, SAMP, RES, CB, ICB, LABEL, PRIMID, ODEPTH, NUL,
       OMASK = 15, OCPID = 22, FORKID, JOINID, ICP, OCP, PCONST, DOMAIN_, UAV = 30, TGSM, TID, GID, TIG, ICOV, TIGF, ODGE = 38, ODLE };
enum { KEEP = 256 };                          /* registers of one kind: Direct3D 11 has fewer of each */

/* ---- memory of one conversion, given back at once; a shader that cannot be converted ends it with its reason */
typedef struct block { struct block *next; size_t used, size; char bytes[]; } block;
typedef struct { char *s; size_t n, cap; } text;
typedef struct { char **at; int n, cap; } list;
typedef struct { int c[4], n; } comps;
typedef struct opnd opnd;
typedef struct { uint32_t imm; opnd *rel; } idx;
struct opnd { int nc, sel, type, dim, mod, mask, swz[4]; uint32_t val[4]; idx idx[3]; };
typedef struct { uint32_t tok; int op; const char *name; const uint32_t *data; uint32_t ndata; opnd **ops; int nops, off[3], sat; uint32_t raw, rest, end; } ins;
typedef struct { const char *name; uint32_t idx, sv, type, reg, mask, used; } sig;
typedef struct { sig *at; uint32_t n; } sigs;
/* a resource: which of these a declaration gives says what it is (0: not given) */
typedef struct { const char *n; int used, dim, has_stride, has_slot, typed, depth; char T; uint32_t stride, slot, words, reg; } res;
typedef struct {
    jmp_buf out; char why[160]; block *mem; int deep;
    const uint8_t *b; size_t nb;
    const uint32_t *w; uint32_t nw; char kind[3]; sigs isgn, osgn; ins *ins; int nins;
    const char *fname; list lines, sin, sout, pre, args; text epi; int ind, nbuf, tmp;
    text jcb, jsrv, juav, jsamp, jattr, jtargets, jflags; int nsamp, ntex, lens;
    res tex[KEEP], uav[KEEP], tg[KEEP]; int ntg;
    struct { uint32_t reg, n; } xt[KEEP]; int nxt; uint32_t interp[KEEP];
    char cmp[KEEP], sw[64]; int nsw;
    uint32_t threads[3]; int hasthreads; const uint32_t *icb; uint32_t nicb; const char *epilogue;
    int vTid, vGid, vTig, vTigf, vCov, vPrim, needlens;
    int tess, cpphase, pcs; uint32_t nh; text jcount, jtess;     /* a vertex shader for a hull shader; a hull shader's phases; what a domain shader reads */
} gen;

__attribute__((noreturn, format(printf, 2, 3))) static void bad(gen *g, const char *f, ...) {
    va_list a; va_start(a, f); vsnprintf(g->why, sizeof g->why, f, a); va_end(a); longjmp(g->out, 1);
}
static void *get(gen *g, size_t n) {
    n = (n + 15) & ~(size_t)15;
    if (!g->mem || g->mem->size - g->mem->used < n) {
        size_t size = n > 65536 ? n : 65536; block *b = malloc(sizeof *b + size);
        if (!b) bad(g, "out of memory");
        *b = (block){g->mem, 0, size}; g->mem = b;
    }
    void *p = g->mem->bytes + g->mem->used; g->mem->used += n; return memset(p, 0, n);
}
__attribute__((format(printf, 2, 3))) static char *F(gen *g, const char *f, ...) {
    va_list a, b; va_start(a, f); va_copy(b, a); int n = vsnprintf(0, 0, f, a); va_end(a);
    char *s = get(g, (size_t)n + 1); vsnprintf(s, (size_t)n + 1, f, b); va_end(b); return s;
}
static void add(gen *g, text *t, const char *s) {
    size_t n = strlen(s);
    if (t->n + n + 1 > t->cap) { size_t cap = (t->n + n + 1) * 2; char *p = get(g, cap); if (t->n) memcpy(p, t->s, t->n); t->s = p; t->cap = cap; }
    memcpy(t->s + t->n, s, n + 1); t->n += n;
}
static const char *str(const text *t) { return t->s ? t->s : ""; }
static void sep(gen *g, text *t, const char *s) { if (t->n) add(g, t, ", "); add(g, t, s); }
static void push(gen *g, list *l, char *s) {
    if (l->n == l->cap) { int cap = l->cap ? l->cap * 2 : 32; char **p = get(g, sizeof *p * (size_t)cap); if (l->n) memcpy(p, l->at, sizeof *p * (size_t)l->n); l->at = p; l->cap = cap; }
    l->at[l->n++] = s;
}
static int is(const char *a, const char *b) { return !strcmp(a, b); }
static int starts(const char *a, const char *b) { return !strncmp(a, b, strlen(b)); }
static int in(const char *a, const char *words) {
    size_t n = strlen(a); if (!n) return 0;
    for (const char *p = words; (p = strstr(p, a)); p++) if ((p == words || p[-1] == ' ') && (!p[n] || p[n] == ' ')) return 1;
    return 0;
}

/* ---- the program: its containers, signatures and instructions */
static uint32_t rd(gen *g, size_t at) { uint32_t v; if (at > g->nb || g->nb - at < 4) bad(g, "cut short"); memcpy(&v, g->b + at, 4); return v; }
static uint32_t W(gen *g, uint32_t p) { if (p >= g->nw) bad(g, "code cut short"); return g->w[p]; }
static uint32_t raw(gen *g, const ins *x, uint32_t k) { if (x->raw + k >= x->end) bad(g, "%s cut short", x->name); return W(g, x->raw + k); }
static uint32_t rest(gen *g, const ins *x, uint32_t k) { if (x->rest + k >= x->end) bad(g, "%s cut short", x->name); return W(g, x->rest + k); }
static sigs signature(gen *g, size_t d, uint32_t size, uint32_t stride) {
    sigs s = {0, rd(g, d)}; size_t end = d + size;
    if (s.n > 256 || end > g->nb) bad(g, "signature");
    s.at = get(g, sizeof *s.at * (s.n + 1));
    for (uint32_t k = 0; k < s.n; k++) {
        size_t q = d + 8 + (size_t)stride * k + (stride > 24 ? 4 : 0)   /* the stream comes first */; size_t name = d + rd(g, q);
        if (name >= end || !memchr(g->b + name, 0, end - name)) bad(g, "signature name");
        s.at[k] = (sig){F(g, "%s", (const char *)g->b + name), rd(g, q + 4), rd(g, q + 8), rd(g, q + 12), rd(g, q + 16), rd(g, q + 20) & 15, rd(g, q + 20) >> 8 & 15};
    }
    return s;
}
static opnd *operand(gen *g, uint32_t *at) {
    if (++g->deep > 16) bad(g, "operand nesting");
    uint32_t p = *at, t = W(g, p++), e = t, s = t >> 4 & 0xff; opnd *o = get(g, sizeof *o);
    o->nc = t & 3; o->sel = t >> 2 & 3; o->type = t >> 12 & 0xff; o->dim = t >> 20 & 3;
    o->mask = o->nc == 2 && o->sel == 0 ? s & 15 : o->nc == 1 ? 1 : 15;
    for (int k = 0; k < 4; k++) o->swz[k] = o->nc == 1 ? 0 : o->sel == 1 ? s >> 2 * k & 3 : o->sel == 2 ? s & 3 : k;
    while (e >> 31) { e = W(g, p++); if ((e & 63) == 1) o->mod = e >> 6 & 0xff; }
    if (o->type == IMM) {
        int n = o->nc == 2 ? 4 : 1;
        for (int k = 0; k < 4; k++) o->val[k] = W(g, p + (uint32_t)(n == 4 ? k : 0));
        p += (uint32_t)n;
    }
    if (o->type == IMM64) bad(g, "double precision");
    for (int k = 0; k < o->dim; k++) {
        uint32_t r = t >> (22 + 3 * k) & 7;
        if (r == 1 || r == 4) bad(g, "64-bit index");
        if (r == 0 || r == 3) o->idx[k].imm = W(g, p++);
        if (r == 2 || r == 3) o->idx[k].rel = operand(g, &p);
    }
    *at = p; g->deep--; return o;
}
static int has_operands(const char *n) {
    if (!starts(n, "dcl_") || in(n, "dcl_resource dcl_constantbuffer dcl_sampler dcl_uav_typed dcl_uav_raw dcl_uav_structured dcl_resource_raw dcl_resource_structured dcl_tgsm_raw dcl_tgsm_structured")) return 1;
    return (starts(n, "dcl_input") || starts(n, "dcl_output")) && !in(n, "dcl_outputtopology dcl_inputprimitive dcl_input_control_point_count dcl_output_control_point_count");
}
static void parse(gen *g, const void *bytes, size_t n) {
    g->b = bytes; g->nb = n;
    if (n < 32 || memcmp(bytes, "DXBC", 4)) bad(g, "not DXBC");
    uint32_t chunks = rd(g, 28), size = 0; size_t code = 0;
    for (uint32_t k = 0; k < chunks; k++) {
        size_t o = rd(g, 32 + (size_t)4 * k); uint32_t z = rd(g, o + 4); const char *t = (const char *)g->b + o;
        if (z > n - o - 8) bad(g, "cut short");
        if (!memcmp(t, "SHDR", 4) || !memcmp(t, "SHEX", 4)) { code = o + 8; size = z; }
        else if (!memcmp(t, "ISGN", 4)) g->isgn = signature(g, o + 8, z, 24);
        else if (!memcmp(t, "ISG1", 4)) g->isgn = signature(g, o + 8, z, 32);      /* with a precision for each, as a shader with min16float has */
        else if (!memcmp(t, "OSGN", 4)) g->osgn = signature(g, o + 8, z, 24);
        else if (!memcmp(t, "OSG1", 4)) g->osgn = signature(g, o + 8, z, 32);
        else if (!memcmp(t, "OSG5", 4)) g->osgn = signature(g, o + 8, z, 28);
        else if (!memcmp(t, "DXIL", 4)) bad(g, "shader model 6 (DXIL)");
    }
    if (!code) bad(g, "no code");
    uint32_t *w = get(g, size + 4); memcpy(w, g->b + code, size & ~3u); g->w = w; g->nw = size / 4;
    uint32_t ver = W(g, 0), end = W(g, 1);
    if (ver >> 16 > 5) bad(g, "program type %u", ver >> 16);
    memcpy(g->kind, &"ps\0vs\0gs\0hs\0ds\0cs"[(ver >> 16) * 3], 3);
    if (end > g->nw) bad(g, "code cut short");
    g->ins = get(g, sizeof *g->ins * ((size_t)end + 1));     /* an instruction is a word or more */
    for (uint32_t i = 2; i < end;) {
        uint32_t t = W(g, i), L = t >> 24 & 0x7f, p = i + 1, e = t; ins *x = &g->ins[g->nins++];
        x->tok = t; x->op = t & 0x7ff; x->sat = t >> 13 & 1;
        if (x->op >= (int)(sizeof ops / sizeof *ops)) bad(g, "opcode %d", x->op);
        x->name = ops[x->op];
        if (x->op == 53) L = W(g, i + 1);
        if (!L || L > end - i) bad(g, "%s cut short", x->name);
        x->end = i + L;
        if (x->op == 53) { if (L < 2) bad(g, "customdata"); x->data = g->w + i + 2; x->ndata = L - 2; i += L; continue; }
        while (e >> 31) { e = W(g, p++); if ((e & 63) == 1) for (int k = 0; k < 3; k++) x->off[k] = (int)((e >> (9 + 4 * k) & 15) ^ 8) - 8; }
        x->raw = p;
        if (has_operands(x->name)) {
            uint32_t lim = starts(x->name, "dcl_") ? p + 1 : x->end; opnd *o[16];
            while (p < lim) { if (x->nops == 16) bad(g, "%s operands", x->name); o[x->nops++] = operand(g, &p); }
            x->ops = get(g, sizeof *o * (size_t)(x->nops + 1)); memcpy(x->ops, o, sizeof *o * (size_t)x->nops);
        }
        x->rest = p; i += L;
    }
}

/* ---- writing Metal */
static const char C[] = "xyzw";
static comps bits(int m) { comps c = {{0}, 0}; for (int k = 0; k < 4; k++) if (m >> k & 1) c.c[c.n++] = k; return c; }
static const comps one = {{0}, 1};
static comps first(int n) { comps c = {{0, 1, 2, 3}, n}; return c; }
static const char *tname(char T) { return T == 'f' ? "float" : T == 'i' ? "int" : "uint"; }
static const char *ty(gen *g, char T, int n) { return n == 1 ? tname(T) : F(g, "%s%d", tname(T), n); }
static const char *let(gen *g, comps c) { char s[5] = ""; for (int k = 0; k < c.n; k++) s[k] = C[c.c[k]]; return F(g, "%s", s); }
static const struct { const char *name; int nc, arr; } TEX[11] = {{0}, {0}, {"texture2d", 1, 0}, {"texture2d", 2, 0}, {"texture2d_ms", 2, 0}, {"texture3d", 3, 0}, {"texturecube", 3, 0},
    {"texture2d_array", 1, 1}, {"texture2d_array", 2, 1}, {"texture2d_ms_array", 2, 1}, {"texturecube_array", 3, 1}};
static int dimof(gen *g, const res *t) { if (t->dim < 2 || t->dim > 10) bad(g, "resource kind %d", t->dim); return t->dim; }
static void w(gen *g, const char *s) { push(g, &g->lines, F(g, "%*s%s", g->ind > 0 ? 4 * g->ind : 0, "", s)); }
#define P(...) w(g, F(g, __VA_ARGS__))
static opnd *op(gen *g, const ins *x, int k) { if (k < 0 || k >= x->nops) bad(g, "%s operands", x->name); return x->ops[k]; }
static uint32_t reg(gen *g, const opnd *o, int k) { if (k >= o->dim) bad(g, "operand index"); return o->idx[k].imm; }
static uint32_t slot(gen *g, const opnd *o) { uint32_t r = reg(g, o, 0); if (r >= KEEP) bad(g, "register %u", r); return r; }
static const char *src(gen *g, const opnd *o, comps c, char T);
static const char *index_(gen *g, const opnd *o, int k) {
    reg(g, o, k); const idx *i = &o->idx[k];
    if (!i->rel) return F(g, "%u", i->imm);
    const char *e = src(g, i->rel, one, 'u'); return i->imm ? F(g, "(%s + %u)", e, i->imm) : e;
}
static const char *base(gen *g, const opnd *o) {
    if (g->kind[0] == 'h' || g->kind[0] == 'd') {
        int hs = g->kind[0] == 'h', t = o->type;
        if (hs && (t == INPUT || t == ICP || (t == OCP && !g->cpphase))) { const char *a = index_(g, o, 0); return F(g, "cp[d_point(T, pid, %s) + %s]", a, index_(g, o, 1)); }
        if (hs && t == OCP) { const char *a = index_(g, o, 0); return F(g, "hp[(%s) * %u + %s]", a, g->nh, index_(g, o, 1)); }
        if (hs && t == PCONST) return F(g, "pc[%s]", index_(g, o, 0));
        if (hs && (t == OCPID || t == FORKID || t == JOINID)) return "vId";
        if (!hs && (t == ICP || t == OCP)) { const char *a = index_(g, o, 0); return F(g, "cp[(T.through ? d_point(T, pid, %s) : (pid * T.m + %s) * T.nh) + %s]", a, a, index_(g, o, 1)); }
        if (!hs && t == PCONST) { g->pcs = 1; return F(g, "pcs[pid * T.nc + %s]", index_(g, o, 0)); }
        if (!hs && t == DOMAIN_) return "vDom";
    }
    switch (o->type) {
    case TEMP: return F(g, "r%u", reg(g, o, 0));
    case INPUT: if (!o->dim) bad(g, "operand index"); return F(g, "v[%s]", index_(g, o, o->dim - 1));
    case OUTPUT: return F(g, "o[%s]", index_(g, o, 0));
    case XTEMP: return F(g, "x%u[%s]", reg(g, o, 0), index_(g, o, 1));
    case CB: return F(g, "cb%u[%s]", reg(g, o, 0), index_(g, o, 1));
    case ICB: return F(g, "icb[%s]", index_(g, o, 0));
    case TID: g->vTid = 1; return "vTid";
    case GID: g->vGid = 1; return "vGid";
    case TIG: g->vTig = 1; return "vTig";
    case TIGF: g->vTigf = 1; return "vTigf";
    case ICOV: g->vCov = 1; return "vCov";
    case PRIMID: g->vPrim = 1; return "vPrim";
    case ODEPTH: case ODGE: case ODLE: return "oDepth";
    case OMASK: return "oMask";
    }
    bad(g, "operand type %d", o->type);
}
/* components c of the operand as type T: f float, u uint, i int */
static const char *src(gen *g, const opnd *o, comps c, char T) {
    const char *e;
    if (o->type == IMM) {
        text v = {0}; for (int k = 0; k < c.n; k++) sep(g, &v, F(g, "0x%xu", o->nc == 2 ? o->val[c.c[k]] : o->val[0]));
        e = F(g, "%s(%s)", ty(g, 'u', c.n), str(&v));
    } else {
        const char *b = base(g, o); comps s = {{0}, c.n}; for (int k = 0; k < c.n; k++) s.c[k] = o->swz[c.c[k]];
        e = F(g, "%s.%s", b, let(g, s));
    }
    if (T != 'u') e = F(g, "as_type<%s>(%s)", ty(g, T, c.n), e);
    if (o->mod & 2) e = F(g, T == 'f' ? "fabs(%s)" : "abs(%s)", e);
    if (o->mod & 1) e = T != 'u' ? F(g, "(-%s)", e) : F(g, "as_type<%s>(-as_type<%s>(%s))", ty(g, 'u', c.n), ty(g, 'i', c.n), e);
    return e;
}
static const char *S(gen *g, const ins *x, int k, comps c, char T) { return src(g, op(g, x, k), c, T); }
/* expression e, as wide as the destination's mask and of type T, into the destination */
static void put(gen *g, const opnd *o, const char *e, char T, int sat) {
    if (o->type == NUL) return;
    comps c = bits(o->mask);
    if (sat) e = F(g, "d_sat(%s)", e);
    if (T != 'u') e = F(g, "as_type<%s>(%s)", ty(g, 'u', c.n), e);
    const char *b = base(g, o);
    if (o->type == ODEPTH || o->type == ODGE || o->type == ODLE) P("oDepth = as_type<float>(%s);", e);
    else if (o->type == OMASK) P("oMask = %s;", e);
    else P("%s.%s = %s;", b, let(g, c), e);
}
static const char *cond(gen *g, const ins *x) { return F(g, "%s %s 0", S(g, x, 0, one, 'u'), x->tok >> 18 & 1 ? "!=" : "=="); }

/* ---- resources */
static res *known(gen *g, res *of, const opnd *o) { res *r = &of[slot(g, o)]; if (!r->used) bad(g, "resource not declared"); return r; }
static res *memory(gen *g, const opnd *o) { return known(g, o->type == UAV ? g->uav : o->type == TGSM ? g->tg : g->tex, o); }
static const char *at(gen *g, const opnd *o, int k, char T) { return src(g, o, (comps){{k}, 1}, T); }
static const char *coord(gen *g, const opnd *o, const res *t) {
    int d = dimof(g, t); const char *u = d == 2 || d == 7 ? F(g, "float2(%s, 0.5f)", at(g, o, 0, 'f')) : src(g, o, first(TEX[d].nc), 'f');
    return TEX[d].arr ? F(g, "%s, uint(max(rint(%s), 0.0f))", u, at(g, o, TEX[d].nc, 'f')) : u;
}
static const char *offs(gen *g, const ins *x, const res *t) {
    if (!x->off[0] && !x->off[1] && !x->off[2]) return "";
    if (t->dim == 3 || t->dim == 8) return F(g, ", int2(%d, %d)", x->off[0], x->off[1]);
    if (t->dim == 2 || t->dim == 7) return F(g, ", int2(%d, 0)", x->off[0]);
    if (t->dim == 5) return F(g, ", int3(%d, %d, %d)", x->off[0], x->off[1], x->off[2]);
    bad(g, "offset on this texture kind");
}
/* a fetched texel, through the resource's swizzle */
static void texel(gen *g, const opnd *d, const opnd *o, const char *e, char T, int depth) {
    if (d->type == NUL) return;
    comps c = bits(d->mask), s = {{0}, c.n}; for (int k = 0; k < c.n; k++) s.c[k] = o->swz[c.c[k]];
    if (depth) e = F(g, "float4(%s)", e);
    if (T != 'u') P("{ %s4 q = %s; %s.%s = as_type<%s>(q.%s); }", tname(T), e, base(g, d), let(g, c), ty(g, 'u', c.n), let(g, s));
    else P("{ uint4 q = %s; %s.%s = q.%s; }", e, base(g, d), let(g, c), let(g, s));
}
/* a word of raw memory (byte address a) or structured memory (element a, byte offset b) */
static const char *word(gen *g, const res *r, const char *a, const char *b) {
    if (!b) return F(g, "((%s) >> 2)", a);
    if (!r->has_stride) bad(g, "structured access");
    return F(g, "((%s) * %uu + ((%s) >> 2))", a, r->stride / 4, b);
}
static const char *uavcoord(gen *g, const opnd *o, const res *t) {
    if (t->dim == 1) return at(g, o, 0, 'u');
    int d = dimof(g, t); const char *q = src(g, o, first(TEX[d].nc), 'u');
    if (d == 2 || d == 7) q = F(g, "uint2(%s, 0u)", q);
    return TEX[d].arr ? F(g, "%s, %s", q, at(g, o, TEX[d].nc, 'u')) : q;
}

/* ---- instructions */
typedef struct { const char *name, *as; } form;
static const char *find(const form *f, const char *name) { for (; f->name; f++) if (is(f->name, name)) return f->as; return 0; }
static const form FLOATS[] = {{"add", "{0} + {1}"}, {"div", "{0} / {1}"}, {"mul", "{0} * {1}"}, {"mad", "{0} * {1} + {2}"}, {"min", "fmin({0}, {1})"}, {"max", "fmax({0}, {1})"}, {"frc", "fract({0})"},
    {"exp", "exp2({0})"}, {"log", "log2({0})"}, {"sqrt", "sqrt({0})"}, {"rsq", "rsqrt({0})"}, {"rcp", "(1.0f / {0})"}, {"round_ne", "rint({0})"}, {"round_ni", "floor({0})"}, {"round_pi", "ceil({0})"},
    {"round_z", "trunc({0})"}, {"deriv_rtx", "dfdx({0})"}, {"deriv_rty", "dfdy({0})"}, {"deriv_rtx_coarse", "dfdx({0})"}, {"deriv_rty_coarse", "dfdy({0})"}, {"deriv_rtx_fine", "dfdx({0})"}, {"deriv_rty_fine", "dfdy({0})"}, {0}};
static const form UINTS[] = {{"and", "{0} & {1}"}, {"or", "{0} | {1}"}, {"xor", "{0} ^ {1}"}, {"not", "~{0}"}, {"iadd", "{0} + {1}"}, {"imad", "{0} * {1} + {2}"}, {"umad", "{0} * {1} + {2}"}, {"ishl", "{0} << ({1} & 31u)"},
    {"ushr", "{0} >> ({1} & 31u)"}, {"umax", "max({0}, {1})"}, {"umin", "min({0}, {1})"}, {"ineg", "(0u - {0})"}, {"countbits", "popcount({0})"}, {"bfrev", "reverse_bits({0})"}, {0}};
static const form INTS[] = {{"imax", "max({0}, {1})"}, {"imin", "min({0}, {1})"}, {0}};
static const form CFLOAT[] = {{"eq", "=="}, {"ge", ">="}, {"lt", "<"}, {"ne", "!="}, {0}}, CINT[] = {{"ieq", "=="}, {"ige", ">="}, {"ilt", "<"}, {"ine", "!="}, {0}}, CUINT[] = {{"ult", "<"}, {"uge", ">="}, {0}};
static const form EACH[] = {{"firstbit_hi", "d_fbh"}, {"firstbit_lo", "d_fbl"}, {"firstbit_shi", "d_fbs"}, {"f32tof16", "d_t16"}, {"f16tof32", "d_f16"}, {"ubfe", "d_ubfe"}, {"ibfe", "d_ibfe"}, {"bfi", "d_bfi"}, {0}};
static const char *fill(gen *g, const ins *x, const char *f, comps c, char T) {
    text t = {0};
    for (; *f; f++) {
        if (*f == '{') { add(g, &t, S(g, x, 1 + f[1] - '0', c, T)); f += 2; }
        else add(g, &t, (char[]){*f, 0});
    }
    return str(&t);
}
static int simple(gen *g, const ins *x) {
    const char *nm = x->name, *f; if (!x->nops) return 0;
    const opnd *d = x->ops[0]; comps c = d->type != NUL ? bits(d->mask) : one; const char *un = ty(g, 'u', c.n);
    if ((f = find(FLOATS, nm))) put(g, d, fill(g, x, f, c, 'f'), 'f', x->sat);
    else if ((f = find(UINTS, nm))) put(g, d, fill(g, x, f, c, 'u'), 'u', 0);
    else if ((f = find(INTS, nm))) put(g, d, fill(g, x, f, c, 'i'), 'i', 0);
    else if ((f = find(CFLOAT, nm)) || find(CINT, nm) || find(CUINT, nm)) {
        char T = f ? 'f' : (f = find(CINT, nm)) ? 'i' : 'u'; if (!f) f = find(CUINT, nm);
        put(g, d, F(g, "select(%s(0u), %s(~0u), %s %s %s)", un, un, S(g, x, 1, c, T), f, S(g, x, 2, c, T)), 'u', 0);
    } else if ((f = find(EACH, nm))) {
        text rows = {0}; char T = is(nm, "f16tof32") ? 'f' : 'u';
        for (int k = 0; k < c.n; k++) { text a = {0}; for (int i = 1; i < x->nops; i++) sep(g, &a, at(g, x->ops[i], c.c[k], is(nm, "f32tof16") ? 'f' : 'u')); sep(g, &rows, F(g, "%s(%s)", f, str(&a))); }
        put(g, d, F(g, "%s(%s)", ty(g, T, c.n), str(&rows)), T, 0);
    } else if (is(nm, "mov")) { char T = x->sat || op(g, x, 1)->mod ? 'f' : 'u'; put(g, d, S(g, x, 1, c, T), T, x->sat); }
    else if (is(nm, "movc")) {
        char T = x->sat || op(g, x, 2)->mod || op(g, x, 3)->mod ? 'f' : 'u';
        put(g, d, F(g, "select(%s, %s, %s != %s(0u))", S(g, x, 3, c, T), S(g, x, 2, c, T), S(g, x, 1, c, 'u'), un), T, x->sat);
    } else if (in(nm, "itof utof")) put(g, d, F(g, "%s(%s)", ty(g, 'f', c.n), S(g, x, 1, c, *nm == 'i' ? 'i' : 'u')), 'f', x->sat);
    else if (in(nm, "ftoi ftou")) put(g, d, F(g, "d_%s(%s)", nm, S(g, x, 1, c, 'f')), 'u', 0);
    else if (is(nm, "ishr")) put(g, d, F(g, "%s >> as_type<%s>(%s & 31u)", S(g, x, 1, c, 'i'), ty(g, 'i', c.n), S(g, x, 2, c, 'u')), 'i', 0);
    else if (in(nm, "dp2 dp3 dp4")) { comps k = first(nm[2] - '0'); put(g, d, F(g, "%s(dot(%s, %s))", ty(g, 'f', c.n), S(g, x, 1, k, 'f'), S(g, x, 2, k, 'f')), 'f', x->sat); }
    else return 0;
    return 1;
}
/* whether word i is in the buffer that is bound. Direct3D gives zero for what is read past its end and drops what is written there; Metal
   reads and writes what lies behind it. Threadgroup memory has no such rule: 0. */
static const char *inside(gen *g, const opnd *o, const res *r, const char *i) { if (o->type == TGSM) return 0; g->needlens = 1; return F(g, "%s < lens[%u] / 4u", i, r->slot); }
static void atomic(gen *g, const ins *x) {
    static const form IMAGE[] = {{"iadd", "fetch_add"}, {"and", "fetch_and"}, {"or", "fetch_or"}, {"xor", "fetch_xor"}, {"umax", "fetch_max"}, {"umin", "fetch_min"}, {"imax", "fetch_max"}, {"imin", "fetch_min"}, {"exch", "exchange"}, {0}};
    static const form BUFFER[] = {{"iadd", "add"}, {"and", "and"}, {"or", "or"}, {"xor", "xor"}, {"umax", "max"}, {"umin", "min"}, {"imax", "max"}, {"imin", "min"}, {0}};
    int imm = starts(x->name, "imm_"), q = imm; const char *o = strstr(x->name, "atomic_") + 7, *f;
    if (in(o, "alloc consume")) {      /* the counter that Direct3D keeps beside the buffer */
        int up = is(o, "alloc"); put(g, op(g, x, 0), F(g, "atomic_fetch_%s_explicit(n%u, 1u, memory_order_relaxed)%s", up ? "add" : "sub", reg(g, op(g, x, 1), 0), up ? "" : " - 1u"), 'u', 0); return;
    }
    const res *r = memory(g, op(g, x, q));
    if (r->T && !r->has_stride) {
        if (is(o, "cmp_store")) bad(g, "compare-store on an image");
        if (r->T == 'f') bad(g, "atomics on float images");
        const char *T = tname(r->T), *cc = uavcoord(g, op(g, x, q + 1), r), *v = S(g, x, q + 2, one, r->T); w(g, "{");
        if ((f = find(IMAGE, o))) P("  %s q = %s.atomic_%s(%s, %s4(%s)).x;", T, r->n, f, cc, T, v);
        else P("  %s4 e_ = %s4(%s); %s c_ = e_.x; while (!%s.atomic_compare_exchange_weak(%s, &e_, %s4(%s)) && e_.x == c_) {} %s q = e_.x;", T, T, v, T, r->n, cc, T, S(g, x, q + 3, one, r->T), T);
        if (imm) put(g, op(g, x, 0), r->T == 'u' ? "q" : "as_type<uint>(q)", 'u', 0);
        w(g, "}"); return;
    }
    const opnd *a = op(g, x, q + 1); const char *i = at(g, a, 0, 'u');
    if (!r->typed) i = word(g, r, i, r->stride ? at(g, a, 1, 'u') : 0);
    int sign = in(o, "imax imin"); const char *T = sign ? "int" : "uint";
    const char *p = F(g, "(%s atomic_%s*)&%s[a]", op(g, x, q)->type == TGSM ? "threadgroup" : "device", T, r->n), *ok, *to; w(g, "{"); P("  uint a = %s;", i);
    ok = inside(g, op(g, x, q), r, "a"); to = ok ? F(g, "  if (%s) ", ok) : "  "; P("  %s q = 0;", T);
    if ((f = find(BUFFER, o))) P("%sq = atomic_fetch_%s_explicit(%s, %s, memory_order_relaxed);", to, f, p, S(g, x, q + 2, one, sign ? 'i' : 'u'));
    else if (is(o, "exch")) P("%sq = atomic_exchange_explicit(%s, %s, memory_order_relaxed);", to, p, S(g, x, q + 2, one, 'u'));
    else P("%s{ uint c = %s; q = c; while (!atomic_compare_exchange_weak_explicit(%s, &q, %s, memory_order_relaxed, memory_order_relaxed) && q == c) {} }", to, S(g, x, q + 2, one, 'u'), p, S(g, x, q + 3, one, 'u'));
    if (imm) put(g, op(g, x, 0), sign ? "as_type<uint>(q)" : "uint(q)", 'u', 0);
    w(g, "}");
}
static void two_results(gen *g, const ins *x) {
    const char *nm = x->name, *e; int k = g->tmp++; char *got[2] = {0};
    for (int j = 0; j < 2; j++) {
        const opnd *d = op(g, x, j); if (d->type == NUL) continue;
        comps q = bits(d->mask); const char *un = ty(g, 'u', q.n);
        #define A(i, T) S(g, x, i, q, T)
        if (is(nm, "udiv")) {
            text t = {0}; for (int z = 0; z < q.n; z++) sep(g, &t, F(g, "%s(%s, %s)", j ? "d_mod" : "d_div", at(g, op(g, x, 2), q.c[z], 'u'), at(g, op(g, x, 3), q.c[z], 'u')));
            e = F(g, "%s(%s)", un, str(&t));
        } else if (in(nm, "imul umul")) {
            char T = *nm == 'i' ? 'i' : 'u'; e = j ? F(g, "%s * %s", A(2, 'u'), A(3, 'u')) : F(g, "mulhi(%s, %s)", A(2, T), A(3, T));
            if (!j && T == 'i') e = F(g, "as_type<%s>(%s)", un, e);
        } else if (is(nm, "uaddc")) e = j ? F(g, "select(%s(0u), %s(1u), %s + %s < %s)", un, un, A(2, 'u'), A(3, 'u'), A(2, 'u')) : F(g, "%s + %s", A(2, 'u'), A(3, 'u'));
        else if (is(nm, "usubb")) e = j ? F(g, "select(%s(0u), %s(1u), %s < %s)", un, un, A(2, 'u'), A(3, 'u')) : F(g, "%s - %s", A(2, 'u'), A(3, 'u'));
        else e = F(g, "select(%s, %s, %s != %s(0u))", A(j ? 4 : 3, 'u'), A(j ? 3 : 4, 'u'), A(2, 'u'), un);
        #undef A
        P("%s p%d_%d = %s;", un, k, j, e); got[j] = F(g, "p%d_%d", k, j);
    }
    for (int j = 0; j < 2; j++) if (got[j]) put(g, x->ops[j], got[j], 'u', 0);
}
static void sample(gen *g, const ins *x) {
    const char *nm = x->name; const res *t = known(g, g->tex, op(g, x, 2)); uint32_t sm = reg(g, op(g, x, 3), 0);
    const char *u = coord(g, op(g, x, 1), t), *of = offs(g, x, t), *e; int ps = is(g->kind, "ps"), d = t->dim;
    if (is(nm, "sample")) e = F(g, "%s.sample(s%u, %s%s%s)", t->n, sm, u, ps ? "" : ", level(0)", of);
    else if (is(nm, "sample_l")) e = F(g, "%s.sample(s%u, %s, level(%s)%s)", t->n, sm, u, S(g, x, 4, one, 'f'), of);
    else if (is(nm, "sample_b")) e = F(g, "%s.sample(s%u, %s, bias(%s)%s)", t->n, sm, u, S(g, x, 4, one, 'f'), of);
    else if (is(nm, "sample_d")) {
        int flat = d == 2 || d == 7; comps k = flat ? one : first(TEX[d].nc); const char *a = S(g, x, 4, k, 'f'), *b = S(g, x, 5, k, 'f');
        if (flat) { a = F(g, "float2(%s, 0.0f)", a); b = F(g, "float2(%s, 0.0f)", b); }
        e = F(g, "%s.sample(s%u, %s, %s(%s, %s)%s)", t->n, sm, u, d == 5 ? "gradient3d" : d == 6 || d == 10 ? "gradientcube" : "gradient2d", a, b, of);
    } else e = F(g, "%s.sample_compare(s%u, %s, %s%s%s)", t->n, sm, u, S(g, x, 4, one, 'f'), is(nm, "sample_c_lz") || !ps ? ", level(0)" : "", of);
    texel(g, op(g, x, 0), op(g, x, 2), e, t->T, t->depth);
}
static void gather(gen *g, const ins *x) {
    const char *nm = x->name, *e, *of; int po = strstr(nm, "_po") != 0; const opnd *ro = op(g, x, po ? 3 : 2), *so = op(g, x, po ? 4 : 3); const res *t = known(g, g->tex, ro);
    uint32_t sm = reg(g, so, 0); const char *u = coord(g, op(g, x, 1), t);
    if (po) of = F(g, ", %s", S(g, x, 2, first(2), 'i'));
    else { of = offs(g, x, t); if (!*of) of = t->dim == 6 || t->dim == 10 ? "" : ", int2(0)"; }
    if (is(nm + strlen(nm) - 2, "_c")) e = F(g, "%s.gather_compare(s%u, %s, %s%s)", t->n, sm, u, S(g, x, x->nops - 1, one, 'f'), of);
    else e = F(g, "%s.gather(s%u, %s%s%s)", t->n, sm, u, of, t->depth ? "" : F(g, ", component::%c", C[so->swz[0]]));
    texel(g, op(g, x, 0), ro, e, t->T, 0);
}
static void load(gen *g, const ins *x) {
    const res *t = known(g, g->tex, op(g, x, 2)); const opnd *o = op(g, x, 1); const char *e;
    if (t->dim == 1) e = F(g, "%s.read(%s)", t->n, at(g, o, 0, 'u'));
    else {
        int d = dimof(g, t), nc = TEX[d].nc; const char *q = src(g, o, first(nc), 'u');
        if (x->off[0] || x->off[1] || x->off[2]) {
            text v = {0}; for (int k = 0; k < nc; k++) sep(g, &v, F(g, "%d", x->off[k]));
            q = F(g, "(%s + %s(%s(%s)))", q, ty(g, 'u', nc), ty(g, 'i', nc), str(&v));
        }
        if (d == 2 || d == 7) q = F(g, "uint2(%s, 0u)", q);
        if (TEX[d].arr) q = F(g, "%s, %s", q, at(g, o, nc, 'u'));
        e = F(g, "%s.read(%s, %s)", t->n, q, is(x->name, "ld_ms") ? S(g, x, 3, one, 'u') : at(g, o, 3, 'u'));
    }
    texel(g, op(g, x, 0), op(g, x, 2), e, t->T, t->depth);
}
static void size_of(gen *g, const ins *x, comps c) {
    const opnd *ro = op(g, x, 2); int ua = ro->type == UAV, mode = x->tok >> 11 & 3, n = 0; const res *t = known(g, ua ? g->uav : g->tex, ro); int d = dimof(g, t), ms = ua || d == 4 || d == 9;
    const char *lv = ms ? "" : S(g, x, 1, one, 'u'), *h[4]; text v = {0};
    h[n++] = F(g, "%s.get_width(%s)", t->n, lv);
    if (d != 2 && d != 7) h[n++] = F(g, "%s.get_height(%s)", t->n, lv);
    if (d == 5) h[n++] = F(g, "%s.get_depth(%s)", t->n, lv);
    if (TEX[d].arr) h[n++] = F(g, "%s.get_array_size()", t->n);
    while (n < 3) h[n++] = "0u";
    h[3] = ms ? "1u" : F(g, "%s.get_num_mip_levels()", t->n);
    for (int k = 0; k < c.n; k++) { int i = ro->swz[c.c[k]]; sep(g, &v, mode == 2 ? h[i] : F(g, "%s%s)", mode == 1 && i < 3 ? "1.0f / float(" : "float(", h[i])); }
    char T = mode == 2 ? 'u' : 'f'; put(g, op(g, x, 0), F(g, "%s(%s)", ty(g, T, c.n), str(&v)), T, 0);
}
static void one_instruction(gen *g, const ins *x) {
    const char *nm = x->name;
    if (simple(g, x) || is(nm, "nop")) return;
    comps c = x->nops ? bits(x->ops[0]->mask) : (comps){{0}, 0};
    if (is(nm, "if")) { P("if (%s) {", cond(g, x)); g->ind++; }
    else if (is(nm, "else")) { g->ind--; w(g, "} else {"); g->ind++; }
    else if (is(nm, "endswitch")) { if (!g->nsw) bad(g, "endswitch"); if (g->sw[--g->nsw]) w(g, "}"); g->ind--; w(g, "}"); }
    else if (in(nm, "endif endloop")) { g->ind--; w(g, "}"); }
    else if (is(nm, "loop")) { w(g, "while (true) {"); g->ind++; }
    else if (is(nm, "break")) w(g, "break;");
    else if (is(nm, "breakc")) P("if (%s) break;", cond(g, x));
    else if (is(nm, "continue")) w(g, "continue;");
    else if (is(nm, "continuec")) P("if (%s) continue;", cond(g, x));
    else if (is(nm, "switch")) { if (g->nsw == sizeof g->sw) bad(g, "switch nesting"); P("switch (%s) {", S(g, x, 0, one, 'u')); g->ind++; g->sw[g->nsw++] = 0; }
    else if (in(nm, "case default")) {     /* each case has its own braces: Metal does not allow jumps past a variable */
        if (!g->nsw) bad(g, "%s", nm);
        if (g->sw[g->nsw - 1]) w(g, "}");
        g->sw[g->nsw - 1] = 1; if (*nm == 'c') P("case 0x%xu: {", op(g, x, 0)->val[0]); else w(g, "default: {");
    }
    else if (is(nm, "ret")) P("{ %s }", g->epilogue);
    else if (is(nm, "retc")) P("if (%s) { %s }", cond(g, x), g->epilogue);
    else if (is(nm, "discard")) P("if (%s) discard_fragment();", cond(g, x));
    else if (is(nm, "sincos")) {
        static const char *const f[] = {"sin", "cos"}; int k = g->tmp;
        for (int j = 0; j < 2; j++) if (op(g, x, j)->type != NUL) { comps q = bits(x->ops[j]->mask); P("%s %s%d = %s(%s);", ty(g, 'f', q.n), f[j], k, f[j], S(g, x, 2, q, 'f')); }
        for (int j = 0; j < 2; j++) put(g, x->ops[j], F(g, "%s%d", f[j], k), 'f', x->sat);
        g->tmp++;
    }
    else if (in(nm, "udiv imul umul uaddc usubb swapc")) two_results(g, x);
    else if (starts(nm, "sample") && !in(nm, "samplepos sampleinfo")) sample(g, x);
    else if (starts(nm, "gather4")) gather(g, x);
    else if (in(nm, "ld ld_ms")) load(g, x);
    else if (is(nm, "ld_uav_typed")) {
        const res *t = known(g, g->uav, op(g, x, 2)); const opnd *a = op(g, x, 1);
        texel(g, op(g, x, 0), x->ops[2], t->typed ? F(g, "%s4((%s ? %s[%s] : 0u), 0, 0, 1)", tname(t->T), inside(g, x->ops[2], t, at(g, a, 0, 'u')), t->n, at(g, a, 0, 'u')) : F(g, "%s.read(%s)", t->n, uavcoord(g, a, t)), t->T, 0);
    }
    else if (is(nm, "store_uav_typed")) {
        const res *t = known(g, g->uav, op(g, x, 0));
        if (t->typed) P("if (%s) %s[%s] = %s;", inside(g, op(g, x, 0), t, S(g, x, 1, one, 'u')), t->n, S(g, x, 1, one, 'u'), S(g, x, 2, one, 'u'));
        else P("%s.write(%s, %s);", t->n, S(g, x, 2, first(4), t->T), uavcoord(g, op(g, x, 1), t));
    }
    else if (in(nm, "ld_raw ld_structured")) {
        int st = is(nm, "ld_structured"), k = g->tmp++; const opnd *ro = op(g, x, st ? 3 : 2); const res *r = memory(g, ro); text v = {0};
        P("uint a%d = %s;", k, word(g, r, S(g, x, 1, one, 'u'), st ? S(g, x, 2, one, 'u') : 0));
        int most = 0, shared = ro->type == TGSM;
        for (int z = 0; z < c.n; z++) { int j = ro->swz[c.c[z]]; if (j > most) most = j; const char *i = F(g, "a%d + %du", k, j), *e = F(g, "%s[%s]", r->n, i); sep(g, &v, shared || st ? e : F(g, "(%s ? %s : 0u)", inside(g, ro, r, i), e)); }
        const char *T = ty(g, 'u', c.n), *e = F(g, "%s(%s)", T, str(&v)); if (!shared && st) e = F(g, "(%s ? %s : %s(0u))", inside(g, ro, r, F(g, "a%d + %du", k, most)), e, T);
        put(g, x->ops[0], e, 'u', 0);
    }
    else if (in(nm, "store_raw store_structured")) {
        int st = is(nm, "store_structured"), k = g->tmp++; const res *r = memory(g, op(g, x, 0));
        P("uint a%d = %s;", k, word(g, r, S(g, x, 1, one, 'u'), st ? S(g, x, 2, one, 'u') : 0));
        for (int j = 0; j < c.n; j++) { const char *ok = inside(g, op(g, x, 0), r, F(g, "a%d + %du", k, j)); P("%s%s[a%d + %du] = %s;", ok ? F(g, "if (%s) ", ok) : "", r->n, k, j, at(g, op(g, x, x->nops - 1), c.c[j], 'u')); }
    }
    else if (strstr(nm, "atomic_")) atomic(g, x);
    else if (is(nm, "sync")) {
        int fl = x->tok >> 11 & 15, image = 0; text m = {0};
        if (fl & 2) add(g, &m, "mem_flags::mem_threadgroup");
        if (fl & 12) add(g, &m, m.n ? " | mem_flags::mem_device" : "mem_flags::mem_device");
        if (!m.n) add(g, &m, "mem_flags::mem_none");
        for (int k = 0; k < KEEP; k++) image |= g->uav[k].T;
        if (image) add(g, &m, " | mem_flags::mem_texture");
        if (is(g->kind, "cs")) P(fl & 1 ? "threadgroup_barrier(%s);" : "atomic_thread_fence(%s, memory_order_seq_cst);", str(&m));
    }
    else if (is(nm, "resinfo")) size_of(g, x, c);
    else if (is(nm, "sampleinfo")) {       /* x is the sample count of a texture or of the target being drawn to, the rest is zero */
        const opnd *o = op(g, x, 1); const char *n = o->type == RES ? F(g, "%s.get_num_samples()", known(g, g->tex, o)->n) : "get_num_samples()"; char T = x->tok >> 11 & 1 ? 'u' : 'f'; text v = {0};
        for (int k = 0; k < c.n; k++) sep(g, &v, o->swz[c.c[k]] == 0 ? F(g, "%s(%s)", tname(T), n) : "0");
        put(g, x->ops[0], F(g, "%s(%s)", ty(g, T, c.n), str(&v)), T, 0);
    }
    else if (is(nm, "lod")) {
        const opnd *ro = op(g, x, 2); const res *t = known(g, g->tex, ro); const char *u = S(g, x, 1, first(TEX[dimof(g, t)].nc), 'f'); uint32_t sm = reg(g, op(g, x, 3), 0); text v = {0};
        const char *h[] = {F(g, "%s.calculate_clamped_lod(s%u, %s)", t->n, sm, u), F(g, "%s.calculate_unclamped_lod(s%u, %s)", t->n, sm, u), "0.0f", "0.0f"};
        for (int k = 0; k < c.n; k++) sep(g, &v, h[ro->swz[c.c[k]]]);
        put(g, x->ops[0], F(g, "%s(%s)", ty(g, 'f', c.n), str(&v)), 'f', 0);
    }
    else if (is(nm, "bufinfo")) {
        const res *r = memory(g, op(g, x, 1)); g->needlens = 1; const char *e;
        if (r->dim == 1) e = F(g, "%s.get_width()", r->n);
        else { if (!r->has_slot) bad(g, "bufinfo"); e = F(g, r->stride ? "lens[%u] / %uu" : "lens[%u]", r->slot, r->stride); }
        put(g, x->ops[0], F(g, "%s(%s)", ty(g, 'u', c.n), e), 'u', 0);
    }
    else bad(g, "%s", nm);
}

/* ---- declarations, and what goes in and out */
static char kind_of(uint32_t v) { return (v & 15) == 3 ? 'i' : (v & 15) == 4 ? 'u' : 'f'; }
#define ARG(...) push(g, &g->args, F(g, __VA_ARGS__))
static void declare(gen *g, const ins *x) {
    const char *nm = x->name;
    if (is(nm, "customdata")) { if (x->tok >> 11 == 3) { g->icb = x->data; g->nicb = x->ndata; } return; }
    if (!starts(nm, "dcl_")) return;
    if (is(nm, "dcl_constantbuffer")) { uint32_t k = reg(g, op(g, x, 0), 0), n = reg(g, x->ops[0], 1); ARG("constant uint4 *cb%u [[buffer(%d)]]", k, g->nbuf); sep(g, &g->jcb, F(g, "[%u, %d, %u]", k, g->nbuf++, n)); }
    else if (is(nm, "dcl_sampler")) { uint32_t k = reg(g, op(g, x, 0), 0); ARG("sampler s%u [[sampler(%d)]]", k, g->nsamp); sep(g, &g->jsamp, F(g, "[%u, %d, %s]", k, g->nsamp, (x->tok >> 11 & 15) == 1 ? "true" : "false")); g->nsamp++; }
    else if (is(nm, "dcl_resource")) {
        uint32_t k = slot(g, op(g, x, 0)); int dim = x->tok >> 11 & 31, ti = g->ntex++; char T = kind_of(rest(g, x, 0)); res *t = &g->tex[k];
        *t = (res){.n = F(g, "t%u", k), .used = 1, .dim = dim, .T = T, .depth = dim != 1 && g->cmp[k]};
        if (dim == 1) ARG("texture_buffer<%s> %s [[texture(%d)]]", tname(T), t->n, ti);
        else { const char *n = TEX[dimof(g, t)].name; if (g->cmp[k] && T == 'f') n = F(g, "depth%s", n + 7); ARG("%s<%s%s> %s [[texture(%d)]]", n, tname(T), strstr(n, "_ms") ? ", access::read" : "", t->n, ti); }
        sep(g, &g->jsrv, F(g, "[%u, %d, \"tex\", %d, \"%s\", %s]", k, ti, dim, tname(T), t->depth ? "true" : "false"));
    }
    else if (in(nm, "dcl_resource_raw dcl_resource_structured")) {
        uint32_t k = slot(g, op(g, x, 0)), st = is(nm, "dcl_resource_raw") ? 0 : rest(g, x, 0); int b = g->nbuf++; ARG("device const uint *t%u [[buffer(%d)]]", k, b);
        g->tex[k] = (res){.n = F(g, "t%u", k), .used = 1, .has_stride = 1, .stride = st, .has_slot = 1, .slot = (uint32_t)b}; sep(g, &g->jsrv, F(g, "[%u, %d, \"buf\", %u, \"uint\", false]", k, b, st));
    }
    else if (is(nm, "dcl_uav_typed")) {
        uint32_t k = slot(g, op(g, x, 0)); int dim = x->tok >> 11 & 31, rd = 0, atom = 0; char T = kind_of(rest(g, x, 0)); res *t = &g->uav[k];
        for (int i = 0; i < g->nins; i++) {
            const ins *y = &g->ins[i];
            if (is(y->name, "ld_uav_typed") && reg(g, op(g, y, 2), 0) == k) rd = 1;
            if (strstr(y->name, "atomic_")) for (int z = 0; z < 2 && z < y->nops; z++) if (y->ops[z]->type == UAV && reg(g, y->ops[z], 0) == k) atom = 1;
        }
        *t = (res){.n = F(g, "u%u", k), .used = 1, .T = T};
        if (atom && dim == 1) { int b = g->nbuf++; ARG("device uint *%s [[buffer(%d)]]", t->n, b); t->has_stride = t->has_slot = t->typed = 1; t->stride = 4; t->slot = (uint32_t)b; sep(g, &g->juav, F(g, "[%u, %d, \"buf\", 4, \"uint\", true]", k, b)); return; }
        t->dim = dim; rd |= atom; int ti = g->ntex++;
        ARG("%s<%s, %s> %s [[texture(%d)]]", dim == 1 ? "texture_buffer" : TEX[dimof(g, t)].name, tname(T), rd ? "access::read_write" : "access::write", t->n, ti);
        sep(g, &g->juav, F(g, "[%u, %d, \"tex\", %d, \"%s\", %s]", k, ti, dim, tname(T), rd ? "true" : "false"));
    }
    else if (in(nm, "dcl_uav_raw dcl_uav_structured")) {
        uint32_t k = slot(g, op(g, x, 0)), st = is(nm, "dcl_uav_raw") ? 0 : rest(g, x, 0); int b = g->nbuf++; ARG("device uint *u%u [[buffer(%d)]]", k, b);
        g->uav[k] = (res){.n = F(g, "u%u", k), .used = 1, .has_stride = 1, .stride = st, .has_slot = 1, .slot = (uint32_t)b}; sep(g, &g->juav, F(g, "[%u, %d, \"buf\", %u, \"uint\", true]", k, b, st));
        for (int i = 0; i < g->nins; i++) if (in(g->ins[i].name, "imm_atomic_alloc imm_atomic_consume") && reg(g, op(g, &g->ins[i], 1), 0) == k) { b = g->nbuf++; ARG("device atomic_uint *n%u [[buffer(%d)]]", k, b); sep(g, &g->jcount, F(g, "[%u, %d]", k, b)); break; }
    }
    else if (in(nm, "dcl_tgsm_raw dcl_tgsm_structured")) {
        uint32_t k = slot(g, op(g, x, 0)), st = is(nm, "dcl_tgsm_raw") ? 0 : rest(g, x, 0); res *t = &g->tg[k]; uint32_t order = t->used ? t->reg : (uint32_t)g->ntg++;
        *t = (res){.n = F(g, "g%u", k), .used = 1, .has_stride = 1, .stride = st, .words = (st ? st * rest(g, x, 1) : rest(g, x, 0)) / 4, .reg = order};
    }
    else if (is(nm, "dcl_temps")) { g->xt[0].reg = 0; g->xt[0].n = raw(g, x, 0); if (g->xt[0].n > 4096) bad(g, "%u registers", g->xt[0].n); }    /* xt[0]: the plain ones */
    else if (is(nm, "dcl_indexableTemp")) {
        uint32_t k = raw(g, x, 0), n = raw(g, x, 1); int i = 1; while (i <= g->nxt && g->xt[i].reg != k) i++;
        if (i == KEEP) bad(g, "indexable registers");
        if (i > g->nxt) g->nxt = i;
        g->xt[i].reg = k; g->xt[i].n = n;
    }
    else if (is(nm, "dcl_thread_group")) { for (uint32_t k = 0; k < 3; k++) g->threads[k] = raw(g, x, k); g->hasthreads = 1; }
    else if (starts(nm, "dcl_input_ps") && op(g, x, 0)->type == INPUT) g->interp[slot(g, x->ops[0])] = x->tok >> 11 & 15;
}
static const char *upper(gen *g, const char *s) { char *u = F(g, "%s", s); for (char *p = u; *p; p++) if (*p >= 'a' && *p <= 'z') *p -= 32; return u; }
static const char *quoted(gen *g, const char *s) {
    text t = {0}; add(g, &t, "\"");
    for (; *s; s++) add(g, &t, *s == '"' || *s == '\\' ? F(g, "\\%c", *s) : (unsigned char)*s < 32 || (unsigned char)*s > 126 ? F(g, "\\u%04x", (unsigned char)*s) : (char[]){*s, 0});
    add(g, &t, "\""); return str(&t);
}
#define PRE(...) push(g, &g->pre, F(g, __VA_ARGS__))
#define IN(...) push(g, &g->sin, F(g, __VA_ARGS__))
#define OUT(...) push(g, &g->sout, F(g, __VA_ARGS__))
#define EPI(...) (g->epi.n ? add(g, &g->epi, " ") : (void)0, add(g, &g->epi, F(g, __VA_ARGS__)))
static void inputs(gen *g) {
    int vs = is(g->kind, "vs"), pos = 0; uint8_t done[64] = {0};
    for (uint32_t i = 0; i < g->isgn.n; i++) {
        const sig *e = &g->isgn.at[i]; const char *n = upper(g, e->name), *sw = let(g, bits((int)e->mask)); uint32_t r = e->reg; int whole = e->type == 1 || e->type == 2;
        if (vs) {
            if (g->tess) {
                if (is(n, "SV_VERTEXID")) PRE("v[%u].%s = d_vid;", r, sw);
                else if (is(n, "SV_INSTANCEID")) PRE("v[%u].%s = d_inst;", r, sw);
                else if ((e->sv && !is(n, "SV_POSITION")) || r > 31) bad(g, "vertex input %s", e->name);
                else { const char *T = e->type == 1 ? "uint" : e->type == 2 ? "int" : "float"; PRE("v[%u] = d_attr(T, %u, d_vertex, d_inst, %s);", r, r, whole ? "1u" : "0x3f800000u"); sep(g, &g->jattr, F(g, "[%s, %u, %u, \"%s\"]", quoted(g, e->name), e->idx, r, T)); }
            }
            else if (is(n, "SV_VERTEXID")) { ARG("uint vid [[vertex_id]]"); ARG("uint bvx [[base_vertex]]"); PRE("v[%u].%s = vid - bvx;", r, sw); }
            else if (is(n, "SV_INSTANCEID")) { ARG("uint iid [[instance_id]]"); ARG("uint bin [[base_instance]]"); PRE("v[%u].%s = iid - bin;", r, sw); }
            else if (e->sv && !is(n, "SV_POSITION")) bad(g, "vertex input %s", e->name);
            else { const char *T = e->type == 1 ? "uint" : e->type == 2 ? "int" : "float"; IN("%s4 a%u [[attribute(%u)]];", T, r, r); PRE("v[%u] = as_type<uint4>(in.a%u);", r, r); sep(g, &g->jattr, F(g, "[%s, %u, %u, \"%s\"]", quoted(g, e->name), e->idx, r, T)); }
        } else {
            if (is(n, "SV_POSITION")) { if (!pos++) ARG("float4 fpos [[position]]"); PRE("v[%u] = as_type<uint4>(float4(fpos.xyz, 1.0f / fpos.w));", r); }
            else if (is(n, "SV_ISFRONTFACE")) { ARG("bool ff [[front_facing]]"); PRE("v[%u].%s = ff ? ~0u : 0u;", r, sw); }
            else if (is(n, "SV_PRIMITIVEID")) { ARG("uint pid [[primitive_id]]"); PRE("v[%u].%s = pid;", r, sw); }
            else if (is(n, "SV_SAMPLEINDEX")) { ARG("uint sid [[sample_id]]"); PRE("v[%u].%s = sid;", r, sw); }
            else if (in(n, "SV_RENDERTARGETARRAYINDEX SV_VIEWPORTARRAYINDEX")) { ARG("uint rta%u [[%s]]", r, strstr(n, "TARGET") ? "render_target_array_index" : "viewport_array_index"); PRE("v[%u].%s = rta%u;", r, sw, r); }
            else if (starts(n, "SV_CLIPDISTANCE") || starts(n, "SV_CULLDISTANCE")) { if (e->used) bad(g, "clip distance read in a pixel shader"); }   /* most only name what the vertex shader hands on */
            else {
                static const char *const how[8] = {"", "flat", "", "centroid_perspective", "center_no_perspective", "centroid_no_perspective", "sample_perspective", "sample_no_perspective"};
                if (r >= 64) bad(g, "input register %u", r);
                if (done[r]) continue;
                done[r] = 1; const char *q = whole ? "flat" : how[g->interp[r] & 7]; if (!whole && g->interp[r] > 7) q = "";
                IN("%s a%u [[user(r%u)%s%s]];", whole ? "uint4" : "float4", r, r, *q ? ", " : "", q); PRE(whole ? "v[%u] = in.a%u;" : "v[%u] = as_type<uint4>(in.a%u);", r, r);
            }
        }
    }
}
static void outputs(gen *g) {
    int vs = !is(g->kind, "ps"), nclip = 0; uint8_t done[64] = {0};
    for (uint32_t i = 0; i < g->osgn.n; i++) {
        const sig *e = &g->osgn.at[i]; const char *n = upper(g, e->name); uint32_t r = e->reg; comps c = bits((int)e->mask); int whole = e->type == 1 || e->type == 2;
        if (vs) {
            if (in(n, "SV_RENDERTARGETARRAYINDEX SV_VIEWPORTARRAYINDEX") && !c.n) bad(g, "empty output");
            if (is(n, "SV_POSITION")) { OUT("float4 pos [[position]];"); EPI("ret.pos = as_type<float4>(o[%u]);", r); }
            else if (is(n, "SV_CLIPDISTANCE")) for (int k = 0; k < c.n; k++) EPI("ret.clip[%d] = as_type<float>(o[%u].%c);", nclip++, r, C[c.c[k]]);
            else if (is(n, "SV_CULLDISTANCE")) bad(g, "cull distance");
            else if (is(n, "SV_RENDERTARGETARRAYINDEX")) { OUT("uint layer [[render_target_array_index]];"); EPI("ret.layer = o[%u].%c;", r, C[c.c[0]]); }
            else if (is(n, "SV_VIEWPORTARRAYINDEX")) { OUT("uint vpi [[viewport_array_index]];"); EPI("ret.vpi = o[%u].%c;", r, C[c.c[0]]); }
            else {
                if (r >= 64) bad(g, "output register %u", r);
                if (done[r]) continue;
                done[r] = 1; OUT("%s a%u [[user(r%u)]];", whole ? "uint4" : "float4", r, r); EPI(whole ? "ret.a%u = o[%u];" : "ret.a%u = as_type<float4>(o[%u]);", r, r);
            }
        }
        else if (is(n, "SV_TARGET")) { const char *T = e->type == 1 ? "uint" : e->type == 2 ? "int" : "float"; OUT("%s4 c%u [[color(%u)]];", T, e->idx, e->idx); EPI("ret.c%u = %s;", e->idx, e->type == 1 ? F(g, "o[%u]", r) : F(g, "as_type<%s4>(o[%u])", T, r)); sep(g, &g->jtargets, F(g, "[%u, \"%s\"]", e->idx, T)); }
        else if (in(n, "SV_DEPTH SV_DEPTHGREATEREQUAL SV_DEPTHLESSEQUAL")) { OUT("float d [[depth(%s)]];", is(n, "SV_DEPTH") ? "any" : n[8] == 'G' ? "greater" : "less"); EPI("ret.d = oDepth;"); sep(g, &g->jflags, "\"depth\""); }
        else if (is(n, "SV_COVERAGE")) { OUT("uint m [[sample_mask]];"); EPI("ret.m = oMask;"); }
        else bad(g, "pixel output %s", e->name);
    }
    if (nclip) { OUT("float clip [[clip_distance]] [%d];", nclip); sep(g, &g->jflags, "\"clip\""); }
}
/* the strings, each once, in their order */
static void joined(gen *g, text *t, const list *l, const char *between) {
    int any = 0;
    for (int i = 0; i < l->n; i++) {
        int seen = 0; for (int k = 0; k < i && !seen; k++) seen = is(l->at[k], l->at[i]);
        if (seen) continue;
        if (any++) add(g, t, between);
        add(g, t, l->at[i]);
    }
}
static uint32_t top(const sigs *s, int *any) { uint32_t m = 0; for (uint32_t i = 0; i < s->n; i++) if (s->at[i].reg < 64) { *any = 1; if (s->at[i].reg > m) m = s->at[i].reg; } return m + 1; }
static void constants(gen *g, text *T) {
    if (!g->nicb) return;
    if (g->nicb % 4) bad(g, "constants");
    text v = {0}; for (uint32_t k = 0; k < g->nicb; k += 4) sep(g, &v, F(g, "uint4(0x%xu, 0x%xu, 0x%xu, 0x%xu)", g->icb[k], g->icb[k + 1], g->icb[k + 2], g->icb[k + 3]));
    add(g, T, F(g, "constant uint4 icb[%u] = {%s};\n", g->nicb / 4, str(&v)));
}
static int said(gen *g, const char *n, int m) { for (int i = 0; i < g->nins; i++) if (is(g->ins[i].name, n)) return g->ins[i].tok >> 11 & m; return 0; }
/* a hull shader as a compute shader that runs once for each patch: its phases one after the other, then what the domain shader and Metal's
   tessellator read */
static void hull(gen *g, text *T) {
    int dom = said(g, "dcl_tessellator_domain", 7), part = said(g, "dcl_tessellator_partitioning", 7), prim = said(g, "dcl_tessellator_output_primitive", 7), m = said(g, "dcl_output_control_point_count", 63), dummy = 0, n = 0, need = dom == 3 ? 6 : 4;
    uint32_t most = 0x42800000, nc = 1, fr[6], fc[6], has = 0; text body = {0}, calls = {0}, take = {0}, give = {0}, params = {0}; g->nh = top(&g->osgn, &dummy);
    for (int i = 0; i < g->nins; i++) { const char *nm = g->ins[i].name; if (is(nm, "dcl_hs_max_tessfactor")) most = raw(g, &g->ins[i], 0); if (is(nm, "hs_control_point_phase")) g->cpphase = 1; }
    if (dom != 2 && dom != 3) bad(g, "a domain of lines");
    if (m < 1 || m > 32) bad(g, "control points");
    g->epilogue = "return;";
    struct { uint32_t times; int cp; char *text; } ph[KEEP];
    for (int i = 0; i < g->nins; i++) {
        if (!in(g->ins[i].name, "hs_control_point_phase hs_fork_phase hs_join_phase")) continue;
        int cp = is(g->ins[i].name, "hs_control_point_phase"); uint32_t times = cp ? (uint32_t)m : 1; text t = {0}; if (n == KEEP) bad(g, "phases");
        g->nxt = 0; g->xt[0].n = 0; g->lines.n = 0;
        for (int k = i + 1; k < g->nins && !in(g->ins[k].name, "hs_control_point_phase hs_fork_phase hs_join_phase"); k++) {
            const ins *x = &g->ins[k];
            if (in(x->name, "dcl_temps dcl_indexableTemp")) declare(g, x);
            else if (in(x->name, "dcl_hs_fork_phase_instance_count dcl_hs_join_phase_instance_count")) times = raw(g, x, 0);
            else if (starts(x->name, "dcl_output") && !cp && x->nops) {
                uint32_t r = reg(g, x->ops[0], 0), v = is(x->name, "dcl_output_siv") ? rest(g, x, 0) : 0; if (r >= 64) bad(g, "patch constants");
                if (r + 1 > nc) nc = r + 1;
                if (v >= 11 && v <= 20) { uint32_t f = v < 17 ? v - 11 : v - 17; comps c = bits(x->ops[0]->mask); if (!c.n) bad(g, "patch constants"); fr[f] = r; fc[f] = (uint32_t)c.c[0]; has |= 1u << f; }
            }
            if (!is(x->name, "customdata") && !starts(x->name, "dcl_")) one_instruction(g, x);
        }
        for (uint32_t k = 0; k < g->xt[0].n; k++) add(g, &t, F(g, "    uint4 r%u = 0;\n", k));
        for (int k = 1; k <= g->nxt; k++) add(g, &t, F(g, "    uint4 x%u[%u] = {};\n", g->xt[k].reg, g->xt[k].n));
        for (int k = 0; k < g->lines.n; k++) { if (k) add(g, &t, "\n"); add(g, &t, g->lines.at[k]); }
        add(g, &t, "\n}\n"); ph[n].times = times; ph[n].cp = cp; ph[n++].text = t.s;
    }
    if (g->needlens) { g->lens = g->nbuf++; ARG("constant uint *lens [[buffer(%d)]]", g->lens); }
    int b = g->nbuf; g->nbuf += 5; ARG("constant d_tess &T [[buffer(%d)]]", b); ARG("device const uint4 *cp [[buffer(%d)]]", b + 1);
    joined(g, &params, &g->args, ", ");
    for (int i = 0; i < g->args.n; i++) {      /* the same names, without their places, for the functions the phases become */
        int seen = 0; for (int k = 0; k < i && !seen; k++) seen = is(g->args.at[k], g->args.at[i]);
        if (seen) continue;
        char *a = F(g, "%s", g->args.at[i]), *z = strstr(a, " [["); if (z) *z = 0;
        sep(g, &take, a); z = a + strlen(a); while (z > a && !strchr(" *&", z[-1])) z--;
        sep(g, &give, z);
    }
    add(g, T, HELP); add(g, T, TESS); constants(g, T);
    for (int k = 0; k < n; k++) {
        add(g, &body, F(g, "static void %s_%d(%s, uint pid, uint id, thread uint4 *hp, thread uint4 *pc, thread uint4 *o) {\n    uint4 vId = uint4(id, 0, 0, 0), vPrim = uint4(pid %% T.patches, 0, 0, 0); (void)vId; (void)vPrim;\n", g->fname, k, str(&take)));
        add(g, &body, ph[k].text);
        add(g, &calls, F(g, "    for (uint i = 0; i < %u; i++) %s_%d(%s, pid, i, hp, pc, %s);\n", ph[k].times, g->fname, k, str(&give), ph[k].cp ? F(g, "hp + i * %u", g->nh) : "pc"));
    }
    uint32_t all = (uint32_t)m * g->nh; add(g, T, str(&body));
    add(g, T, F(g, "kernel void %s(%s, device uint4 *out [[buffer(%d)]], device uint4 *pcs [[buffer(%d)]], device half *fac [[buffer(%d)]], uint pid [[thread_position_in_grid]]) {\n    if (pid >= T.patches * T.insts) return;\n    uint4 hp[%u] = {}, pc[%u] = {};\n", g->fname, str(&params), b + 2, b + 3, b + 4, g->cpphase ? all : 1, nc));
    add(g, T, str(&calls));
    for (int k = 0; k < need; k++) add(g, T, F(g, "    fac[pid * %d + %d] = half(%s);\n", need, k, has >> k & 1 ? F(g, "min(as_type<float>(pc[%u].%c), as_type<float>(0x%xu))", fr[k], C[fc[k]], most) : "0.0f"));
    if (g->cpphase) add(g, T, F(g, "    for (uint k = 0; k < %u; k++) out[pid * %u + k] = hp[k];\n", all, all));
    add(g, T, F(g, "    if (T.nc) for (uint k = 0; k < %u; k++) pcs[pid * %u + k] = pc[k];\n}\n", nc, nc));
    add(g, &g->jtess, F(g, ", \"tess\": [%d, %d, %d, %d, %d], \"hull\": [%d, %d, %d, %d, %u, %u, %d]", b, b + 1, b + 2, b + 3, b + 4, dom, part, prim, m, g->nh, nc, !g->cpphase));
}
static void convert(gen *g, text *T, text *J) {
    int vs = is(g->kind, "vs"), ps = is(g->kind, "ps"), ds = is(g->kind, "ds"), early = 0, any = 0, dummy = 0, placed = !g->osgn.n; const char *patch = ""; text tg = {0};
    if (is(g->kind, "gs")) bad(g, "geometry shader");
    for (uint32_t i = 0; i < g->osgn.n; i++) placed |= is(upper(g, g->osgn.at[i].name), "SV_POSITION");
    if (vs && !g->tess && !placed) bad(g, "vertex shader without a position: made with its hull shader");
    for (int i = 0; i < g->nins; i++) {
        const ins *x = &g->ins[i];
        if (starts(x->name, "sample_c") || starts(x->name, "gather4_c") || starts(x->name, "gather4_po_c")) g->cmp[slot(g, op(g, x, strstr(x->name, "_po") ? 3 : 2))] = 1;
        if (is(x->name, "dcl_globalFlags") && x->tok >> 13 & 1) early = 1;
    }
    for (int i = 0; i < g->nins; i++) declare(g, &g->ins[i]);
    g->lens = -1;
    if (is(g->kind, "hs")) { hull(g, T); goto bindings; }
    if (vs || ps) inputs(g);
    if (ps || ds || (vs && !g->tess)) outputs(g);
    uint32_t nv = top(&g->isgn, &any), no = top(&g->osgn, &dummy);
    g->epilogue = g->sout.n ? F(g, "%s return ret;", str(&g->epi)) : g->tess ? F(g, "for (uint k = 0; k < %u; k++) cp[d_id * %u + k] = o[k]; return;", no, no) : "return;";
    for (int i = 0; i < g->nins; i++) if (!is(g->ins[i].name, "customdata") && !starts(g->ins[i].name, "dcl_")) one_instruction(g, &g->ins[i]);
    const struct { int need; const char *name, *type, *at; } system[] = {{g->vTid, "vTid", "uint3", "thread_position_in_grid"}, {g->vGid, "vGid", "uint3", "threadgroup_position_in_grid"},
        {g->vTig, "vTig", "uint3", "thread_position_in_threadgroup"}, {g->vTigf, "vTigf", "uint", "thread_index_in_threadgroup"}, {g->vCov, "vCov", "uint", "sample_mask"}, {g->vPrim, "vPrim", "uint", "primitive_id"}};
    for (int i = 0; i < 6; i++) if (system[i].need) { if (ds && i == 5) { PRE("uint4 vPrim = uint4(pid %% T.patches, 0, 0, 0);"); continue; } ARG("%s %s_ [[%s]]", system[i].type, system[i].name, system[i].at); PRE("uint4 %s = uint4(%s_%s);", system[i].name, system[i].name, system[i].type[4] ? ", 0" : ", 0, 0, 0"); }
    if (g->needlens) { g->lens = g->nbuf++; ARG("constant uint *lens [[buffer(%d)]]", g->lens); }
    if (g->tess) {
        int b = g->nbuf; g->nbuf += 2; ARG("constant d_tess &T [[buffer(%d)]]", b); ARG("device uint4 *cp [[buffer(%d)]]", b + 1); ARG("uint d_id [[thread_position_in_grid]]");
        add(g, &g->jtess, F(g, ", \"tess\": [%d, %d], \"nv\": %u", b, b + 1, no));
    }
    if (ds) {
        int b = g->nbuf, dom = said(g, "dcl_tessellator_domain", 7), n = said(g, "dcl_input_control_point_count", 63); g->nbuf += 2 + g->pcs;
        ARG("constant d_tess &T [[buffer(%d)]]", b); ARG("device const uint4 *cp [[buffer(%d)]]", b + 1); ARG("uint pid [[patch_id]]"); if (g->pcs) ARG("device const uint4 *pcs [[buffer(%d)]]", b + 2);
        if ((dom != 2 && dom != 3) || n < 1 || n > 32) bad(g, "a domain of lines");
        ARG("float%d dom [[position_in_patch]]", dom == 2 ? 3 : 2); PRE("uint4 vDom = uint4(as_type<uint%d>(dom), %s);", dom == 2 ? 3 : 2, dom == 2 ? "0" : "0, 0");
        patch = F(g, "[[patch(%s, %d)]] ", dom == 2 ? "triangle" : "quad", n); add(g, &g->jtess, F(g, ", \"tess\": [%d, %d, %d]", b, b + 1, g->pcs ? b + 2 : -1));
    }
    text args = {0};
    if (g->sin.n) { add(g, &args, "In in [[stage_in]]"); if (g->args.n || g->ntg) add(g, &args, ", "); }
    for (int i = 0; i < g->ntg; i++) for (int k = 0; k < KEEP; k++) if (g->tg[k].used && g->tg[k].reg == (uint32_t)i) { ARG("threadgroup uint *%s [[threadgroup(%d)]]", g->tg[k].n, i); sep(g, &tg, F(g, "%u", g->tg[k].words * 4)); }
    joined(g, &args, &g->args, ", ");
    add(g, T, HELP);
    if (g->tess || ds) add(g, T, TESS);
    constants(g, T);
    if (g->sin.n) { add(g, T, "struct In { "); for (int i = 0; i < g->sin.n; i++) { if (i) add(g, T, " "); add(g, T, g->sin.at[i]); } add(g, T, " };\n"); }
    if (g->sout.n) { add(g, T, "struct Out { "); joined(g, T, &g->sout, " "); add(g, T, " };\n"); }
    add(g, T, F(g, "%s%s%s %s(%s) {\n", patch, g->tess ? "kernel " : vs || ds ? "vertex " : ps ? early ? "[[early_fragment_tests]] fragment " : "fragment " : "kernel ", g->sout.n ? "Out" : "void", g->fname, str(&args)));
    if (g->sout.n) add(g, T, "    Out ret = {};\n");
    if (any) add(g, T, F(g, "    uint4 v[%u] = {};\n", nv));
    if (g->sout.n) add(g, T, F(g, "    uint4 o[%u] = {}; float oDepth = 0; uint oMask = ~0u; (void)oDepth; (void)oMask;\n", no));
    for (uint32_t k = 0; k < g->xt[0].n; k++) add(g, T, F(g, "    uint4 r%u = 0;\n", k));
    for (int k = 1; k <= g->nxt; k++) add(g, T, F(g, "    uint4 x%u[%u] = {};\n", g->xt[k].reg, g->xt[k].n));
    if (g->tess) add(g, T, F(g, "    if (d_id >= T.verts * T.insts) return; uint d_inst = d_id / T.verts, d_vid = d_id %% T.verts; if (T.isize && !T.unique) d_vid = d_index(T, d_vid); uint d_vertex = d_vid + (T.isize ? uint(T.base) : T.first);\n    uint4 o[%u] = {};\n", no));
    for (int i = 0; i < g->pre.n; i++) add(g, T, F(g, "    %s\n", g->pre.at[i]));
    for (int i = 0; i < g->lines.n; i++) { if (i) add(g, T, "\n"); add(g, T, g->lines.at[i]); }
    add(g, T, "\n}\n");
bindings:
    add(g, J, F(g, "{\"kind\": \"%s\", \"cb\": [%s], \"srv\": [%s], \"uav\": [%s], \"samp\": [%s], \"attr\": [%s], \"targets\": [%s], \"flags\": [%s], \"tgsm\": [%s], \"threads\": [%s], \"nbuf\": %d, \"lens\": %d%s%s}",
        g->kind, str(&g->jcb), str(&g->jsrv), str(&g->juav), str(&g->jsamp), str(&g->jattr), str(&g->jtargets), str(&g->jflags), str(&tg), g->hasthreads ? F(g, "%u, %u, %u", g->threads[0], g->threads[1], g->threads[2]) : "", g->nbuf, g->lens, str(&g->jtess), g->jcount.n ? F(g, ", \"count\": [%s]", str(&g->jcount)) : ""));
}
/* a geometry shader that hands on each of its three vertices unchanged and names the slice from one of their values: which
   register and component of the vertex shader that is */
static int names_slice(gen *g, uint32_t *r_, int *c_) {
    const sig *lay = 0; int got = 0; uint32_t n = 0;
    for (uint32_t i = 0; i < g->osgn.n; i++) if (is(upper(g, g->osgn.at[i].name), "SV_RENDERTARGETARRAYINDEX")) { if (lay) return 0; lay = &g->osgn.at[i]; }
    if (!lay) return 0;
    for (int i = 0; i < g->nins; i++) {
        const ins *x = &g->ins[i];
        if (starts(x->name, "dcl_") || is(x->name, "ret")) continue;
        if (in(x->name, "emit_stream emit cut cut_stream emit_then_cut emit_then_cut_stream")) { n += starts(x->name, "emit"); continue; }
        if (!is(x->name, "mov") || op(g, x, 0)->type != OUTPUT || op(g, x, 1)->type != INPUT) return 0;
        const opnd *o = x->ops[0], *v = x->ops[1]; uint32_t r = reg(g, o, 0), from = reg(g, v, 0), ir = reg(g, v, 1); comps c = bits(o->mask);
        if (v->idx[0].rel) return 0;
        if (r == lay->reg && o->mask & (int)lay->mask) { int k = v->swz[c.c[0]]; if (got && (*r_ != ir || *c_ != k)) return 0; got = 1; *r_ = ir; *c_ = k; }
        else { if (from != n || ir != r) return 0; for (int k = 0; k < c.n; k++) if (v->swz[c.c[k]] != c.c[k]) return 0; }
    }
    return n == 3 && got;
}
static void drop(gen *g) { for (block *b = g->mem, *next; b; b = next) { next = b->next; free(b); } g->mem = 0; }

int daisy_dxbc(const void *code, size_t n, const char *name, const void *gs, size_t gn, char **metal, char **bind, char *why, size_t room) {
    gen *volatile g = calloc(1, sizeof *g); uint32_t r = 0; int c = 0; volatile int tess = 0; *metal = *bind = 0;
    if (!g) return 0;
    g->fname = name; g->ind = 1;
    if (!setjmp(g->out)) {
        text T = {0}, J = {0};
        if (gs) {
            gen *geo = calloc(1, sizeof *geo); if (!geo) bad(g, "out of memory");
            int ok = 0; if (!setjmp(geo->out)) { parse(geo, gs, gn); if (is(geo->kind, "hs")) ok = tess = 1; else ok = names_slice(geo, &r, &c); }
            drop(geo); free(geo);
            if (!ok) bad(g, "geometry shader form not handled");
        }
        parse(g, code, n);
        if (tess) { if (!is(g->kind, "vs")) bad(g, "not a vertex shader"); g->tess = 1; gs = 0; }
        if (is(g->kind, "gs") && !gs && names_slice(g, &r, &c)) add(g, &J, "{\"pass\": 1}");
        else {
            if (gs) for (uint32_t i = 0; i < g->osgn.n; i++) { sig *e = &g->osgn.at[i]; if (e->reg == r && e->mask >> c & 1) { e->name = "SV_RenderTargetArrayIndex"; e->sv = 4; } }
            convert(g, &T, &J);
        }
        if (T.s) *metal = strdup(T.s);
        *bind = strdup(J.s);
    } else if (why && room) snprintf(why, room, "%s", g->why);
    drop(g); free(g); return *bind != 0;
}
#endif
