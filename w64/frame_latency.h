/* Included by d3d11.m: how many frames a program may be ahead of the GPU (IDXGISwapChain2), for Direct3D 11 and 12.
   A swap chain made with DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT gives the program a semaphore. The program waits for it before it starts
   a frame, and gets one back when the GPU is done with a frame that it has shown. Without it Unity starts a frame only when its render thread has
   shown the one before, and its two threads never work at the same time.
   As in Windows: one frame until the program asks for more, at most 16. A semaphore has no name here and stays when its handle is closed. */
enum { WAITABLE = 0x40, MOST_AHEAD = 16 };
#define NOT_WAITABLE 0x887a0001u   /* DXGI_ERROR_INVALID_CALL */
struct latency { void *free; uint32_t most; };   /* in shadow of a swap chain, which destroy frees */
static void latency_make(obj *s) {
    if (!(s->st[16] & WAITABLE) || s->shadow) return;
    WINAPI64 void *(*make)(void *, int, int, void *) = w64_native_fn("kernel32.dll", "CreateSemaphoreW");
    struct latency *l = calloc(1, sizeof *l); l->most = 1; l->free = make ? make(0, 1, MOST_AHEAD, 0) : 0; s->shadow = l; }
static void latency_free(void *h, int n) { WINAPI64 int (*give)(void *, int, int *) = w64_native_fn("kernel32.dll", "ReleaseSemaphore"); if (give && h) give(h, n, 0); }
/* c shows a frame of s: call it before c is committed */
static void latency_shown(obj *s, id<MTLCommandBuffer> c) { struct latency *l = s->shadow; if (!l) return; void *h = l->free; [c addCompletedHandler:^(id<MTLCommandBuffer> b) { latency_free(h, 1); }]; }
M(IDXGISwapChain2, SetMaximumFrameLatency, uint32_t, obj *s, uint32_t n) {
    struct latency *l = s->shadow; if (!l || !n || n > MOST_AHEAD) return NOT_WAITABLE;
    uint32_t was = l->most; l->most = n; if (n > was) latency_free(l->free, n - was); return 0; }   /* for fewer, the program waits for the difference itself */
M(IDXGISwapChain2, GetMaximumFrameLatency, uint32_t, obj *s, uint32_t *n) { struct latency *l = s->shadow; if (!l) return NOT_WAITABLE; *n = l->most; return 0; }
M(IDXGISwapChain2, GetFrameLatencyWaitableObject, void *, obj *s) { struct latency *l = s->shadow; return l ? l->free : 0; }
