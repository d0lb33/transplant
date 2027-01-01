/* What the program's threads get from the system, shared by the PE32 and PE32+ runtimes. */
#pragma once
#include <pthread.h>
#include <pthread/qos.h>
#include <stdint.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <mach/thread_policy.h>
/* A priority as a macOS or iOS class, which decides the kind of core a thread runs on, how much power it may use and how
   exactly a sleep ends. A thread can only set its own. */
static inline void thread_qos(int p) {
    if (p > 0) pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
    else if (p >= -1) pthread_set_qos_class_self_np(QOS_CLASS_USER_INITIATED, 5 * p);
    else pthread_set_qos_class_self_np(p <= -15 ? QOS_CLASS_UTILITY : QOS_CLASS_DEFAULT, 0);
}
/* This thread before all others, for sound: a class only shares the cores evenly with the game's other threads, and when all are busy its
   turn can be 40 ms away. It is for work of a few ms in each 10; one that takes much longer gets an ordinary turn from the system again.
   It stays so: the system takes no class for such a thread. */
static inline int thread_sound(void) {
    mach_timebase_info_data_t t; mach_timebase_info(&t); double ms = 1e6 * t.denom / t.numer;
    thread_time_constraint_policy_data_t p = {(uint32_t)(10 * ms), (uint32_t)(4 * ms), (uint32_t)(10 * ms), 1};
    return !thread_policy_set(pthread_mach_thread_np(pthread_self()), THREAD_TIME_CONSTRAINT_POLICY, (thread_policy_t)&p, THREAD_TIME_CONSTRAINT_POLICY_COUNT);
}
/* Our own stack for a thread that Windows would give `windows` bytes. The program's calls are calls of the processor on
   arm64 (arm64/pinned.h), each with a frame here that may be larger than the program's own. Only what is used takes memory. */
static inline void thread_stack(pthread_attr_t *a, uint64_t windows) {
    pthread_attr_setstacksize(a, ((windows < 1 << 20 ? 1 << 20 : windows) * 3 + (1 << 20) + 0xffff) & ~0xffffull);
}
