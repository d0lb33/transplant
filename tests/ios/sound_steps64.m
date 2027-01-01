// WASAPI output (w64/game.m) into a device that takes its sound in larger gulps than the program is woken for, as an iPhone does.
#include <AudioToolbox/AudioToolbox.h>
#include <pthread.h>
#include <unistd.h>
static AudioQueueOutputCallback g_cb; static void *g_u; static struct AudioQueueBuffer g_b[3]; static int g_nb, g_started; static float g_heard[48000 * 8][2]; static int g_n;
static OSStatus q_new(const AudioStreamBasicDescription *d, AudioQueueOutputCallback cb, void *u, AudioQueueRef *q) { g_cb = cb; g_u = u; *q = (AudioQueueRef)&g_cb; return 0; }
static OSStatus q_alloc(uint32_t n, AudioQueueBufferRef *b) { struct AudioQueueBuffer t = {.mAudioDataBytesCapacity = n, .mAudioData = calloc(1, n)}; memcpy(&g_b[g_nb], &t, sizeof t); *b = &g_b[g_nb++]; return 0; }
#include "../../runtime/Background.h"
#undef AudioQueueStart
#undef AudioQueuePause
#undef AudioQueueStop
#undef AudioQueueDispose
#define AudioQueueNewOutput(d, cb, u, a, b, c, q) q_new(d, cb, u, q)
#define AudioQueueAllocateBuffer(q, n, b) q_alloc(n, b)
#define AudioQueueEnqueueBuffer(q, b, n, d) 0
#define AudioQueueStart(q, at) (g_started = 1, 0)
#define AudioQueuePause(q) (g_started = 0)
#define AudioQueueStop(q, now) 0
#define AudioQueueDispose(q, now) 0
#include "../../w64/game.m"
#undef NDEBUG
#include <assert.h>
static pthread_mutex_t m = PTHREAD_MUTEX_INITIALIZER; static pthread_cond_t c = PTHREAD_COND_INITIALIZER; static int set, wakes;
static H int set_event(void *e) { pthread_mutex_lock(&m); set = 1; wakes++; pthread_cond_signal(&c); pthread_mutex_unlock(&m); return 1; }   /* an event that resets itself: twice in a row is once */
void *w64_native_fn(const char *d, const char *n) { return strcmp(n, "SetEvent") ? 0 : (void *)set_event; }
void w64_thread_attach(void) {} int w64_trace_on(void) { return 0; } int w64_thread_prio(void) { return 1; }
static acl *a; static uint32_t block, size; static int one, run = 1;
static void *program(void *u) {   /* writes 1, 2, 3 ... : a gap is seen as a zero, a loss as a step */
    float at = 0; void *p; uint32_t pad; while (run) { pthread_mutex_lock(&m); while (!set) pthread_cond_wait(&c, &m); set = 0; pthread_mutex_unlock(&m);
        for (;;) { ac_pad(a, &pad); if (size - pad < block) break; assert(!ar_get(&a->ren, block, &p)); for (uint32_t i = 0; i < block; i++) ((float *)p)[2 * i] = ((float *)p)[2 * i + 1] = ++at; ar_rel(&a->ren, block, 0); if (one) break; } } return 0; }
int main(int argc, char **argv) {
    int gulp = atoi(argv[1]); block = atoi(argv[2]); int64_t dur = atoll(argv[3]); one = atoi(argv[4]);
    a = (acl *)mk(ac_vt, sizeof *a); a->v = 1; pthread_mutex_init(&a->m, 0); a->ren = (com){ar_vt, 1}; a->clk = (com){ck_vt, 1};
    uint8_t *w = calloc(1, 40); uint16_t h[8] = {3, 2, 0, 0, 0, 0, 8, 32}; uint32_t r = 48000, bs = 384000; memcpy(w, h, 16); memcpy(w + 4, &r, 4); memcpy(w + 8, &bs, 4);
    assert(!ac_init(a, 0, 0x40000, dur, 0, w, 0) && !ac_ev(a, &set) && !ac_size(a, &size)); pthread_t t; pthread_create(&t, 0, program, 0); assert(!ac_start(a) && g_started);
    /* the device: `gulp` frames at a time from three buffers of 10 ms, each filled again at once */
    uint64_t t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW), pos = 0, q = 0; int from = 480, buf = 0; uint32_t left = 480; static float *cur; cur = g_b[0].mAudioData;
    for (int i = 0; i < 48000 * 4 / gulp; i++) { uint64_t due = t0 + (uint64_t)(i + 1) * gulp * 1000000000ull / 48000, now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW); if (due > now) usleep((due - now) / 1000);
        for (int k = gulp; k;) { int n = k < left ? k : left; memcpy(g_heard[g_n], cur, n * 8); g_n += n; cur += 2 * n; left -= n; k -= n; if (!left) { g_cb(g_u, 0, &g_b[buf]); buf = (buf + 1) % 3; cur = g_b[buf].mAudioData; left = 480; } } }
    uint64_t played, x; ck_pos(&a->clk, &played, &x); int i = 0, gaps = 0, lost = 0; while (i < g_n && !g_heard[i][0]) i++; int first = i; float want = g_heard[i][0]; assert(want == 1);
    for (; i < g_n; i++) { if (!g_heard[i][0]) { if (g_heard[i - 1][0]) gaps++; continue; } if (g_heard[i][0] != want) lost++; want = g_heard[i][0] + 1; }
    printf("gaps %d lost %d first after %d ms\n", gaps, lost, first / 48); fprintf(stderr, "ring %u, woken %d times, played %llu of %d\n", size, wakes, played, g_n);
    assert(played <= g_n + 1440 && played + first + 1440 * 2 >= g_n); assert(!ac_stop(a) && !ac_reset(a)); ck_pos(&a->clk, &played, &x); assert(!played); run = 0; ac_rel(a); usleep(30000); return 0; }
