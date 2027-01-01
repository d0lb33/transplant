// How far a program may be ahead of the GPU (w64/frame_latency.h): the semaphore of a swap chain, as Windows counts it.
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 0; }
int pe2_present_surface(CAMetalLayer *ly, id<MTLTexture> src, id<MTLCommandBuffer> cb, void (*draw)(id<MTLTexture>, id<MTLTexture>)) { return 1; }
NSView *w64_view(void *h) { return nil; }
static void unused(void) {} void *a64_cb(void *f) { return f; }
static _Atomic int held = -1; static int most;
static WINAPI64 void *semaphore(void *s, int n, int max, void *name) { assert(!name); held = n; most = max; return &held; }
static WINAPI64 int release(void *h, int n, int *was) { assert(h == &held && n > 0); held += n; return 1; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }
void *w64_native_fn(const char *dll, const char *name) {
    if (!strcmp(name, "CreateSemaphoreW")) return semaphore;
    if (!strcmp(name, "ReleaseSemaphore")) return release;
    return unused; }
int main(void) { @autoreleasepool {
    init(); uint32_t d[18] = {64, 32, 0, 1, 28, 0, 0, 1, 0, 0x20, 2}; d[14] = 1; d[15] = 4; uint32_t n = 42;
    // Without the flag there is nothing to wait for, and the calls are refused.
    obj *s = mkswap(d); assert(held == -1 && !w_IDXGISwapChain2_GetFrameLatencyWaitableObject(s));
    assert(w_IDXGISwapChain2_SetMaximumFrameLatency(s, 2) == NOT_WAITABLE && w_IDXGISwapChain2_GetMaximumFrameLatency(s, &n) == NOT_WAITABLE && n == 42);
    assert(strstr(s->also, "IDXGISwapChain2"));   // what a program asks for before it uses them
    d[16] = WAITABLE; s = mkswap(d);
    assert(w_IDXGISwapChain2_GetFrameLatencyWaitableObject(s) == &held && held == 1 && most == 16);
    assert(!w_IDXGISwapChain2_GetMaximumFrameLatency(s, &n) && n == 1);
    assert(!w_IDXGISwapChain2_SetMaximumFrameLatency(s, 3) && held == 3);   // two more may start
    assert(!w_IDXGISwapChain2_SetMaximumFrameLatency(s, 2) && held == 3);   // the program waits for the one too many
    assert(w_IDXGISwapChain2_SetMaximumFrameLatency(s, 0) == NOT_WAITABLE && w_IDXGISwapChain2_SetMaximumFrameLatency(s, 17) == NOT_WAITABLE);
    assert(!w_IDXGISwapChain2_GetMaximumFrameLatency(s, &n) && n == 2);
    // A shown frame gives one back, and only when the GPU is done with it.
    held = 0; id<MTLSharedEvent> e = [g_dev newSharedEvent]; [cb() encodeWaitForEvent:e value:1];
    w_IDXGISwapChain_Present(s, 0, 0); usleep(50000); assert(held == 0);
    e.signaledValue = 1; [g_last waitUntilCompleted]; for (int i = 0; i < 200 && !held; i++) usleep(1000); assert(held == 1);
    w_IDXGISwapChain_Present(s, 0, 1); flush(1); usleep(20000); assert(held == 1);   // DXGI_PRESENT_TEST shows nothing
    puts("ok"); return 0; } }
