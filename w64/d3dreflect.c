/* D3DReflect: what a Direct3D 10/11 shader says about itself (ID3D11ShaderReflection). A program asks for the constant
   buffers with their variables, for what is bound where, and for its inputs and outputs, and lays out its own data by the
   answers. They come from the shader's containers: RDEF (names), ISGN, OSGN and PCSG (signatures), STAT (counts). */
#include <CommonCrypto/CommonDigest.h>
#include "w64.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#define E_FAIL 0x80004005u
#define E_INVALIDARG 0x80070057u
#define E_NOINTERFACE 0x80004002u

/* what Windows declares in d3d11shader.h, in its layout */
typedef struct { uint32_t version; const char *creator; uint32_t flags, buffers, bound, inputs, outputs, counts[31]; } shader_desc;
typedef struct { const char *name; uint32_t type, point, count, flags, returns, dimension, samples; } bind_desc;
typedef struct { const char *name; uint32_t type, variables, size, flags; } buffer_desc;
typedef struct { const char *name; uint32_t start, size, flags; const void *value; uint32_t texture, textures, sampler, samplers; } variable_desc;
typedef struct { uint32_t class_, type, rows, columns, elements, members, offset; const char *name; } type_desc;
typedef struct { const char *name; uint32_t index, reg, value, component; uint8_t mask, used; uint32_t stream, precision; } parameter_desc;

typedef struct reflection reflection;
typedef struct type { void **vt; type_desc d; struct type *member; const char **names; uint32_t at; } type;
typedef struct { void **vt; variable_desc d; type *t; void *buffer; } variable;
typedef struct { void **vt; buffer_desc d; variable *v; } buffer;
typedef struct { parameter_desc *p; uint32_t n; } parameters;
struct reflection { void **vt; int ref; uint8_t *b; size_t n, rdef, rend; uint32_t stat[64], nstat, version, flags, nbuffers, nbinds, threads[3], sampled; uint64_t needs;
    const char *creator; int five; buffer *buffers; bind_desc *binds; parameters in, out, patch; void *mem[4096]; int nmem; };

static uint32_t rd(const reflection *r, size_t at) { uint32_t v = 0; if (at + 4 <= r->n) memcpy(&v, r->b + at, 4); return v; }
static uint32_t rd16(const reflection *r, size_t at) { uint16_t v = 0; if (at + 2 <= r->n) memcpy(&v, r->b + at, 2); return v; }
static void *get(reflection *r, size_t n, size_t each) { return r->nmem < 4096 && n < 65536 ? r->mem[r->nmem++] = calloc(n ? n : 1, each) : 0; }
/* a string of a container that spans [from, end) */
static const char *text(const reflection *r, size_t from, size_t end, uint32_t at) { size_t p = from + at; return at && p < end && memchr(r->b + p, 0, end - p) ? (const char *)r->b + p : ""; }
static const char *name_at(const reflection *r, uint32_t at) { return text(r, r->rdef, r->rend, at); }
static void *variable_vt[4], *type_vt[11], *buffer_vt[3], *reflection_vt[22];
/* what a wrong index or name gives: an object whose GetDesc fails, never a null pointer */
static type no_type = {type_vt}; static variable no_variable = {variable_vt, .t = &no_type}; static buffer no_buffer = {buffer_vt};

static int read_type(reflection *r, type *t, uint32_t at, uint32_t offset, int depth) {
    size_t p = r->rdef + at; *t = (type){.vt = type_vt, .at = at};
    if (depth > 16 || p + 16 > r->rend) return 0;
    t->d = (type_desc){rd16(r, p), rd16(r, p + 2), rd16(r, p + 4), rd16(r, p + 6), rd16(r, p + 8), rd16(r, p + 10), offset, r->five ? name_at(r, rd(r, p + 32)) : ""};
    uint32_t n = t->d.members, from = rd(r, p + 12);
    if (!n) return 1;
    if (r->rdef + from + 12ull * n > r->rend || !(t->member = get(r, n, sizeof *t->member)) || !(t->names = get(r, n, sizeof *t->names))) return 0;
    for (uint32_t k = 0; k < n; k++) {
        size_t m = r->rdef + from + 12ull * k; t->names[k] = name_at(r, rd(r, m));
        if (!read_type(r, &t->member[k], rd(r, m + 4), rd(r, m + 8), depth + 1)) return 0;
    }
    return 1;
}
static int read_rdef(reflection *r) {
    size_t p = r->rdef; if (p + 28 > r->rend) return 0;
    uint32_t nb = rd(r, p), at = rd(r, p + 4), ns = rd(r, p + 8), sat = rd(r, p + 12); r->five = rd16(r, p + 16) >> 8 >= 5;
    r->flags = rd(r, p + 20); r->creator = name_at(r, rd(r, p + 24)); r->nbuffers = nb; r->nbinds = ns;
    uint32_t bind = 32, var = r->five ? 40 : 24;
    if (r->five && !memcmp(r->b + p + 28, "RD11", 4)) { bind = rd(r, p + 40); var = rd(r, p + 44); if (bind < 32 || var < 24) return 0; }   /* sizes: header, buffer, binding, variable, type, member */
    if (at + 24ull * nb > r->rend - p || sat + (uint64_t)bind * ns > r->rend - p) return 0;
    if (!(r->buffers = get(r, nb, sizeof *r->buffers)) || !(r->binds = get(r, ns, sizeof *r->binds))) return 0;
    for (uint32_t k = 0; k < ns; k++) { size_t q = p + sat + (size_t)bind * k; r->binds[k] = (bind_desc){name_at(r, rd(r, q)), rd(r, q + 4), rd(r, q + 20), rd(r, q + 24), rd(r, q + 28), rd(r, q + 8), rd(r, q + 12), rd(r, q + 16)}; }
    for (uint32_t k = 0; k < nb; k++) {
        size_t q = p + at + 24ull * k; uint32_t n = rd(r, q + 4), vat = rd(r, q + 8); buffer *b = &r->buffers[k];
        *b = (buffer){buffer_vt, {name_at(r, rd(r, q)), rd(r, q + 20), n, rd(r, q + 12), rd(r, q + 16)}, 0};
        if (vat + (uint64_t)var * n > r->rend - p || !(b->v = get(r, n, sizeof *b->v))) return 0;
        for (uint32_t i = 0; i < n; i++) {
            size_t v = p + vat + (size_t)var * i; uint32_t size = rd(r, v + 8), value = rd(r, v + 20);
            b->v[i] = (variable){variable_vt, {name_at(r, rd(r, v)), rd(r, v + 4), size, rd(r, v + 12), value && p + value + (uint64_t)size <= r->rend ? r->b + p + value : 0, ~0u, 0, ~0u, 0}, 0, b};
            if (var >= 40) { b->v[i].d.texture = rd(r, v + 24); b->v[i].d.textures = rd(r, v + 28); b->v[i].d.sampler = rd(r, v + 32); b->v[i].d.samplers = rd(r, v + 36); }
            if (!(b->v[i].t = get(r, 1, sizeof(type))) || !read_type(r, b->v[i].t, rd(r, v + 16), 0, 0)) return 0;
        }
    }
    return 1;
}
/* the signature names a pixel shader's targets without their number */
static uint32_t meaning(const char *n, uint32_t v) {
    static const struct { const char *n; uint32_t v; } of[] = {{"sv_target", 64}, {"sv_depth", 65}, {"sv_coverage", 66}, {"sv_depthgreaterequal", 67}, {"sv_depthlessequal", 68}, {"sv_stencilref", 69}, {"sv_innercoverage", 70}};
    for (size_t i = 0; !v && i < sizeof of / sizeof *of; i++) if (!strcasecmp(n, of[i].n)) return of[i].v;
    return v;
}
static int read_signature(reflection *r, parameters *s, size_t p, size_t end, uint32_t stride) {
    uint32_t n = rd(r, p), lead = stride > 24 ? 4 : 0; if (n > 1024 || p + 8 + (uint64_t)stride * n > end || !(s->p = get(r, n, sizeof *s->p))) return 0;
    s->n = n;
    for (uint32_t k = 0; k < n; k++) {
        size_t q = p + 8 + (size_t)stride * k + lead; const char *name = text(r, p, end, rd(r, q));
        s->p[k] = (parameter_desc){name, rd(r, q + 4), rd(r, q + 16), meaning(name, rd(r, q + 8)), rd(r, q + 12), (uint8_t)rd(r, q + 20), (uint8_t)(rd(r, q + 20) >> 8), lead ? rd(r, q - 4) : 0, stride == 32 ? rd(r, q + 24) : 0};
        if (!strcasecmp(name, "sv_sampleindex")) r->sampled = 1;
    }
    return 1;
}
static void read_code(reflection *r, size_t p, size_t end) {
    r->version = rd(r, p);
    for (size_t i = p + 8; i + 4 <= end;) {
        uint32_t t = rd(r, i), op = t & 0x7ff, n = op == 53 ? rd(r, i + 4) : t >> 24 & 0x7f;
        if (op == 155 && n >= 4) for (int k = 0; k < 3; k++) r->threads[k] = rd(r, i + 4 + 4 * (size_t)k);     /* dcl_thread_group */
        if ((op == 98 || op == 100) && (t >> 11 & 15) >= 6) r->sampled = 1;                                      /* dcl_input_ps, _siv: once per sample */
        if (!n) break;
        i += 4 * (size_t)n;
    }
}

/* ---- types, variables and constant buffers: no reference count, they live as long as the reflection */
static WINAPI64 uint32_t type_desc_(type *t, type_desc *d) { if (t == &no_type) return E_FAIL; if (!d) return E_FAIL; *d = t->d; return 0; }
static WINAPI64 type *type_member(type *t, uint32_t i) { return i < t->d.members && t->member ? &t->member[i] : &no_type; }
static WINAPI64 type *type_named(type *t, const char *n) { for (uint32_t i = 0; n && t->names && i < t->d.members; i++) if (!strcmp(n, t->names[i])) return &t->member[i]; return &no_type; }
static WINAPI64 const char *type_name(type *t, uint32_t i) { return i < t->d.members && t->names ? t->names[i] : 0; }
static WINAPI64 uint32_t type_equal(type *t, type *o) { return t == &no_type ? E_FAIL : t != o && t->at != (o ? o->at : 0); }     /* S_FALSE: another type */
static WINAPI64 void *type_none(type *t) { return 0; }
static WINAPI64 void *type_none_at(type *t, uint32_t i) { return 0; }
static WINAPI64 uint32_t type_none_n(type *t) { return 0; }
static WINAPI64 uint32_t type_not(type *t, type *o) { return t == &no_type ? E_FAIL : t != o; }
static void *type_vt[11] = {type_desc_, type_member, type_named, type_name, type_equal, type_none, type_none, type_none_n, type_none_at, type_not, type_not};
static WINAPI64 uint32_t variable_desc_(variable *v, variable_desc *d) { if (v == &no_variable || !d) return E_FAIL; *d = v->d; return 0; }
static WINAPI64 type *variable_type(variable *v) { return v->t; }
static WINAPI64 void *variable_buffer(variable *v) { return v->buffer ? v->buffer : &no_buffer; }
static WINAPI64 uint32_t variable_slot(variable *v, uint32_t i) { return ~0u; }
static void *variable_vt[4] = {variable_desc_, variable_type, variable_buffer, variable_slot};
static WINAPI64 uint32_t buffer_desc_(buffer *b, buffer_desc *d) { if (b == &no_buffer || !d) return E_FAIL; *d = b->d; return 0; }
static WINAPI64 variable *buffer_at(buffer *b, uint32_t i) { return i < b->d.variables && b->v ? &b->v[i] : &no_variable; }
static WINAPI64 variable *buffer_named(buffer *b, const char *n) { for (uint32_t i = 0; n && b->v && i < b->d.variables; i++) if (!strcmp(n, b->v[i].d.name)) return &b->v[i]; return &no_variable; }
static void *buffer_vt[3] = {buffer_desc_, buffer_at, buffer_named};

/* ---- the reflection */
static const uint8_t unknown_iid[16] = {0, 0, 0, 0, 0, 0, 0, 0, 0xc0, 0, 0, 0, 0, 0, 0, 0x46};
static const uint8_t iids[][16] = {
    {0xa1, 0x6c, 0x53, 0x8d, 0xca, 0x0c, 0x56, 0x49, 0xa8, 0x37, 0x78, 0x69, 0x63, 0x75, 0x55, 0x84},     /* ID3D11ShaderReflection, d3dcompiler_47 */
    {0x19, 0x37, 0x23, 0x0a, 0x60, 0x39, 0x78, 0x45, 0x9d, 0x7c, 0x20, 0x3b, 0x8b, 0x1d, 0x9c, 0xc1}};     /* the same methods, d3dcompiler_43 to _46 */
static int offered(const uint8_t *i) { return i && (!memcmp(i, unknown_iid, 16) || !memcmp(i, iids[0], 16) || !memcmp(i, iids[1], 16)); }
static WINAPI64 uint32_t r_query(reflection *r, const uint8_t *i, void **o) { if (!o) return E_INVALIDARG; if (!offered(i)) { *o = 0; return E_NOINTERFACE; } __sync_add_and_fetch(&r->ref, 1); *o = r; return 0; }
static WINAPI64 uint32_t r_addref(reflection *r) { return (uint32_t)__sync_add_and_fetch(&r->ref, 1); }
static void drop(reflection *r) { for (int i = 0; i < r->nmem; i++) free(r->mem[i]); free(r->b); free(r); }
static WINAPI64 uint32_t r_release(reflection *r) { int n = __sync_sub_and_fetch(&r->ref, 1); if (!n) drop(r); return (uint32_t)n; }
static uint32_t stat_(const reflection *r, uint32_t i) { return i < r->nstat ? r->stat[i] : 0; }
static WINAPI64 uint32_t r_desc(reflection *r, shader_desc *d) {
    if (!d) return E_FAIL;
    *d = (shader_desc){r->version, r->creator, r->flags, r->nbuffers, r->nbinds, r->in.n, r->out.n, {0}};
    /* where each count of the description stands in STAT: instructions, temporaries, arrays, definitions, declarations, texture
       normal, load, compare, bias, gradient, float, int, uint, static and dynamic branches, macros, array, cut, emit, topology,
       vertices, primitive */
    static const uint8_t from[] = {0, 1, 10, 2, 3, 14, 15, 16, 17, 18, 4, 5, 6, 7, 8, 9, 11, 12, 13, 24, 25, 23};
    for (uint32_t i = 0; i < sizeof from; i++) d->counts[i] = stat_(r, from[i]);
    d->counts[22] = r->patch.n; d->counts[24] = stat_(r, 29); d->counts[25] = stat_(r, 30); d->counts[26] = stat_(r, 31); d->counts[27] = stat_(r, 32);
    return 0;
}
static WINAPI64 buffer *r_buffer(reflection *r, uint32_t i) { return i < r->nbuffers ? &r->buffers[i] : &no_buffer; }
static WINAPI64 buffer *r_buffer_named(reflection *r, const char *n) { for (uint32_t i = 0; n && i < r->nbuffers; i++) if (!strcmp(n, r->buffers[i].d.name)) return &r->buffers[i]; return &no_buffer; }
static WINAPI64 uint32_t r_bind(reflection *r, uint32_t i, bind_desc *d) { if (!d || i >= r->nbinds) return E_INVALIDARG; *d = r->binds[i]; return 0; }
static WINAPI64 uint32_t r_bind_named(reflection *r, const char *n, bind_desc *d) { for (uint32_t i = 0; n && d && i < r->nbinds; i++) if (!strcmp(n, r->binds[i].name)) { *d = r->binds[i]; return 0; } return E_INVALIDARG; }
static uint32_t parameter(const parameters *p, uint32_t i, parameter_desc *d) { if (!d || i >= p->n) return E_INVALIDARG; *d = p->p[i]; return 0; }
static WINAPI64 uint32_t r_in(reflection *r, uint32_t i, parameter_desc *d) { return parameter(&r->in, i, d); }
static WINAPI64 uint32_t r_out(reflection *r, uint32_t i, parameter_desc *d) { return parameter(&r->out, i, d); }
static WINAPI64 uint32_t r_patch(reflection *r, uint32_t i, parameter_desc *d) { return parameter(&r->patch, i, d); }
static WINAPI64 variable *r_variable(reflection *r, const char *n) { for (uint32_t i = 0; i < r->nbuffers; i++) for (uint32_t k = 0; n && k < r->buffers[i].d.variables; k++) if (!strcmp(n, r->buffers[i].v[k].d.name)) return &r->buffers[i].v[k]; return &no_variable; }
static WINAPI64 uint32_t r_mov(reflection *r) { return stat_(r, 19); }
static WINAPI64 uint32_t r_movc(reflection *r) { return stat_(r, 20); }
static WINAPI64 uint32_t r_conversion(reflection *r) { return stat_(r, 21); }
static WINAPI64 uint32_t r_bitwise(reflection *r) { return stat_(r, 22); }
static WINAPI64 uint32_t r_primitive(reflection *r) { return stat_(r, 23); }
static WINAPI64 int r_sampled(reflection *r) { return (int)r->sampled; }
static WINAPI64 uint32_t r_interfaces(reflection *r) { return 0; }
static WINAPI64 uint32_t r_level(reflection *r, uint32_t *l) { if (!l) return E_INVALIDARG; uint32_t v = r->version & 0xff; *l = v >= 0x50 ? 0xb000 : v == 0x41 ? 0xa100 : 0xa000; return 0; }
static WINAPI64 uint32_t r_threads(reflection *r, uint32_t *x, uint32_t *y, uint32_t *z) { if (x) *x = r->threads[0]; if (y) *y = r->threads[1]; if (z) *z = r->threads[2]; return r->threads[0] * r->threads[1] * r->threads[2]; }
static WINAPI64 uint64_t r_needs(reflection *r) { return r->needs; }
static void *reflection_vt[22] = {r_query, r_addref, r_release, r_desc, r_buffer, r_buffer_named, r_bind, r_in, r_out, r_patch, r_variable, r_bind_named, r_mov, r_movc, r_conversion, r_bitwise, r_primitive, r_sampled, r_interfaces, r_level, r_threads, r_needs};

static WINAPI64 uint32_t d3dreflect(const void *code, uint64_t n, const uint8_t *iid, void **out) {
    if (out) *out = 0;
    if (!code || !out || n < 32 || n > 1u << 28 || memcmp(code, "DXBC", 4)) return E_INVALIDARG;
    if (!offered(iid)) return E_NOINTERFACE;
    reflection *r = calloc(1, sizeof *r); if (!r) return 0x8007000eu;
    r->vt = reflection_vt; r->ref = 1; r->n = n; r->creator = ""; if (!(r->b = malloc(n))) { free(r); return 0x8007000eu; }
    memcpy(r->b, code, n); uint32_t chunks = rd(r, 28); int ok = chunks <= (n - 32) / 4;
    for (uint32_t k = 0; ok && k < chunks; k++) {
        size_t o = rd(r, 32 + 4 * (size_t)k), p = o + 8, z = rd(r, o + 4), end = p + z; if (p > n || end > n) { ok = 0; break; }
        const char *t = (const char *)r->b + o;
        #define IS(x) !memcmp(t, x, 4)
        if (IS("RDEF")) { r->rdef = p; r->rend = end; ok = read_rdef(r); }
        else if (IS("ISGN")) ok = read_signature(r, &r->in, p, end, 24);
        else if (IS("ISG1")) ok = read_signature(r, &r->in, p, end, 32);
        else if (IS("OSGN")) ok = read_signature(r, &r->out, p, end, 24);
        else if (IS("OSG5")) ok = read_signature(r, &r->out, p, end, 28);
        else if (IS("OSG1")) ok = read_signature(r, &r->out, p, end, 32);
        else if (IS("PCSG")) ok = read_signature(r, &r->patch, p, end, 24);
        else if (IS("PSG1")) ok = read_signature(r, &r->patch, p, end, 32);
        else if (IS("SHDR") || IS("SHEX")) read_code(r, p, end);
        else if (IS("SFI0") && z >= 8) memcpy(&r->needs, r->b + p, 8);
        else if (IS("STAT")) { r->nstat = z / 4 < 64 ? (uint32_t)(z / 4) : 64; memcpy(r->stat, r->b + p, r->nstat * 4); }
        #undef IS
    }
    if (!ok) { fprintf(stderr, "d3d11: D3DReflect: a shader description that cannot be read\n"); drop(r); return E_INVALIDARG; }
    *out = r; return 0;
}
W64ADDR(d3dcompiler_47, D3DReflect, d3dreflect) W64ADDR(d3dcompiler_46, D3DReflect, d3dreflect) W64ADDR(d3dcompiler_43, D3DReflect, d3dreflect)

/* ---- D3DGetInputSignatureBlob: a container with the shader's input signature alone, for CreateInputLayout. Its checksum
   is MD5's own steps with the length put in another place. */
static void sum(const uint8_t *p, size_t n, uint32_t o[4]) {
    CC_MD5_CTX c; CC_MD5_Init(&c); size_t rest = n % 64; CC_MD5_Update(&c, p, (CC_LONG)(n - rest)); uint8_t b[128] = {0}; uint32_t bits = (uint32_t)n * 8, odd = bits >> 2 | 1; size_t z = rest < 56 ? 64 : 128;
    if (z == 64) { memcpy(b, &bits, 4); memcpy(b + 4, p + n - rest, rest); b[4 + rest] = 0x80; } else { memcpy(b, p + n - rest, rest); b[rest] = 0x80; memcpy(b + 64, &bits, 4); }
    memcpy(b + z - 4, &odd, 4); CC_MD5_Update(&c, b, (CC_LONG)z); o[0] = c.A; o[1] = c.B; o[2] = c.C; o[3] = c.D; }
uint8_t *w64_input_signature(const uint8_t *b, uint64_t n, uint32_t *size) {
    uint32_t h[8]; if (!b || n < 32) return 0; memcpy(h, b, 32); uint32_t total = h[6], parts = h[7]; if (h[0] != 0x43425844 || total > n || parts > (total - 32) / 4) return 0;
    for (uint32_t i = 0; i < parts; i++) { uint32_t o, z; memcpy(&o, b + 32 + 4 * i, 4); if (o > total - 8 || total < 8) return 0; memcpy(&z, b + o + 4, 4); if (z > total - 8 - o) return 0;
        if (memcmp(b + o, "ISGN", 4) && memcmp(b + o, "ISG1", 4)) continue;
        uint32_t t = 36 + 8 + z, k[9] = {0x43425844, 0, 0, 0, 0, 1, t, 1, 36}; uint8_t *r = malloc(t); if (!r) return 0; memcpy(r, k, 36); memcpy(r + 36, b + o, 8 + z); uint32_t c[4]; sum(r + 20, t - 20, c); memcpy(r + 4, c, 16); *size = t; return r; }
    return 0; }
