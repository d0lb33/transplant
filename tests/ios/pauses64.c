// A garbage collector pauses the program's threads, reads where each is and lets them go on, while they are inside the system (w64/k32.c).
// Asking the system for another thread's port takes a lock that a paused thread may hold: then nothing ever goes on again.
#include "../../w64/k32.c"
#undef NDEBUG
#include <assert.h>
const w64_mod *w64_main; int w64_argc; char **w64_argv; uint8_t *w64_teb(void) { static _Thread_local uint8_t t[8192]; return t; } int w64_main_service(void) { return 0; } void w64_thread_attach(void) {} cpu_t *a64_cpu(void) { return 0; } void a64_stack_size(uint64_t n, int e) {} void *a64_cb(void *p) { return p; }
enum { THREADS = 6 };
static _Atomic long turns[THREADS]; static _Atomic int stop; static pthread_t first;
static uint32_t busy(void *p) { while (!stop) { assert(pthread_mach_thread_np(first)); turns[(long)p]++; } return 7; }
static uint32_t brief(void *p) { return 5; }
int main(void) {
    first = pthread_self(); obj *t[THREADS]; alarm(30);
    for (long i = 0; i < THREADS; i++) assert((t[i] = (obj *)thr((void *)busy, (void *)i, 0, 0, 0, 0)) && t[i]->port);
    for (int i = 0; i < THREADS; i++) while (!turns[i]) usleep(100);
    for (int round = 0; round < 3000; round++) {
        for (int i = 0; i < THREADS; i++) assert(!w_KERNEL32_SuspendThread(t[i]));
        long was[THREADS]; for (int i = 0; i < THREADS; i++) { arm_thread_state64_t s; mach_msg_type_number_t n = ARM_THREAD_STATE64_COUNT; assert(!thread_get_state(t[i]->port, ARM_THREAD_STATE64, (thread_state_t)&s, &n)); was[i] = turns[i]; }
        for (int i = 0; i < THREADS; i++) assert(turns[i] == was[i]);                       /* paused */
        for (int i = 0; i < THREADS; i++) assert(w_KERNEL32_ResumeThread(t[i]) == 1);
    }
    for (int i = 0; i < THREADS; i++) { long was = turns[i]; while (turns[i] == was) usleep(100); } puts("go on ok");
    /* made paused, and let go once */
    obj *late = (obj *)thr((void *)brief, 0, 0, 0, 1, 0); assert(late && late->port); usleep(20000); assert(!late->done && w_KERNEL32_ResumeThread(late) == 1); while (!__atomic_load_n(&late->done, __ATOMIC_ACQUIRE)) usleep(100); assert(late->code == 5 && w_KERNEL32_ResumeThread(late) == ~0u && w_KERNEL32_SuspendThread(late) == ~0u); puts("late ok");
    stop = 1; for (int i = 0; i < THREADS; i++) while (!__atomic_load_n(&t[i]->done, __ATOMIC_ACQUIRE)) usleep(100); puts("end ok"); return 0; }
