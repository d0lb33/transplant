// What a program hangs on a Direct3D object is there when it reads it back, and goes with the object (w64/private_data.h).
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 0; }
static void unused(void) {} void *a64_cb(void *f) { return f; }   /* the methods here are our own code */
void *w64_native_fn(const char *dll, const char *name) { return !strcmp(name, "AddRef") ? (void *)c_addref : !strcmp(name, "Release") ? (void *)c_release : unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }
/* an object of the program's, which counts */
struct mine { void **vt; int ref; };
static WINAPI64 uint32_t up(struct mine *m) { return ++m->ref; }
static WINAPI64 uint32_t down(struct mine *m) { return --m->ref; }
static void *vt[] = {0, up, down};
static const uint8_t A[16] = {1}, B[16] = {2};
/* get, set and set_object of one kind of object, which is released at the end */
#define TRY(o, get, set, set_object, gone) do { \
    struct mine m = {vt, 1}, m2 = {vt, 1}; uint32_t n = 8; void *p = 0; char text[8] = "", *none = 0; \
    assert(get(o, A, &n, &p) == 0x887a0002u && !n && !p); \
    assert(!set_object(o, A, &m) && m.ref == 2); assert(!set(o, B, 5, "name") && !set(o, B, 6, "title")); \
    n = 8; assert(!get(o, A, &n, &p) && n == 8 && p == &m && m.ref == 3); m.ref--; \
    n = 0; assert(!get(o, B, &n, 0) && n == 6); n = 5; assert(get(o, B, &n, text) == 0x887a0003u && n == 6 && !*text); assert(!get(o, B, &n, text) && !strcmp(text, "title")); \
    n = 7; assert(get(o, A, &n, &none) == 0x887a0003u && !none && m.ref == 2);      /* no reference when it does not fit */ \
    assert(!set_object(o, A, &m2) && m.ref == 1 && m2.ref == 2); assert(!set(o, B, 0, 0) && set(o, B, 0, 0) == 1 && get(o, B, &n, 0) == 0x887a0002u); \
    assert(!set_object(o, A, 0) && m2.ref == 1 && !set_object(o, A, &m)); assert(get(o, 0, &n, 0) == 0x80070057u && get(o, A, 0, 0) == 0x80070057u && set(o, 0, 1, "") == 0x80070057u); \
    gone(o); assert(m.ref == 1); } while (0)
int main(void) { @autoreleasepool {
    obj *t = mk(K_TEX, "ID3D11Texture2D", "ID3D11DeviceChild ID3D11Resource"); TRY(t, c_getpriv, c_setpriv, c_setobj, c_release);
    t12 *r = mk12(T_FENCE, "ID3D12Fence", "ID3D12Object"); TRY(r, t_getpriv, t_setpriv, t_setobj, t_release);
    /* one of ours can hang on another: Reach's staging texture */
    obj *a = mk(K_TEX, "ID3D11Texture2D", ""), *b = mk(K_TEX, "ID3D11Texture2D", ""); struct mine m = {vt, 1}; c_setobj(b, A, &m); c_setobj(a, B, b); assert(b->ref == 2); c_release(b); assert(m.ref == 2); c_release(a); assert(m.ref == 1);
    /* the methods that a program finds */
    assert(r_ID3D11Texture2D_SetPrivateData.fn == (void *)c_setpriv && r_ID3D12Resource_SetPrivateDataInterface.fn == (void *)t_setobj && r_ID3D11Texture2D_SetPrivateDataInterface.fn == (void *)c_setobj && r_ID3D11Device_SetPrivateData.fn == (void *)c_setpriv);
    puts("ok"); return 0; } }
