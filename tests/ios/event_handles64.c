/* Windows events in mixed waits, during close, and on I/O completion. */
#include "../../w64/k32.c"
#include <assert.h>

const w64_mod *w64_main;
int w64_argc;
char **w64_argv;
uint8_t *w64_teb(void) { static _Thread_local uint8_t t[8192]; return t; }

static uint64_t pending;
int w64_main_service(void) {
    /* A window callback can close the last handle while a wait is parked. */
    if (pending) {
        uint64_t id = pending;
        pending = 0;
        assert(w_KERNEL32_CloseHandle(id));
        assert(!w_KERNEL32_SetEvent((void *)id));
        assert(!w_KERNEL32_OpenEventW(0, 0, u"pending"));
        uint64_t other = w_KERNEL32_CreateEventW(NULL, 1, 1, u"pending");
        assert(other && other != id && w_KERNEL32_CloseHandle(other));
    }
    return 0;
}

static void io_events(void) {
    uint64_t e = w_KERNEL32_CreateEventA(NULL, 0, 0, NULL);
    assert(e && (int32_t)e == (int64_t)e && !(e & 3));
    uint64_t file = 0x123, ov[4] = {0, 0, 0, e | 1};
    void *port = (void *)w_KERNEL32_CreateIoCompletionPort(file, 0, 17, 1);
    uint32_t n;
    uint64_t key;
    void *result;
    assert(port && w64_io_done(file, ov, 31, 0));
    assert(!w64_wait1((void *)e, 0));
    assert(!w_KERNEL32_GetQueuedCompletionStatus(port, &n, &key, &result, 0));
    ov[3] = e;
    w64_io_signal(file, ov);
    assert(!w64_wait1((void *)e, 0));
    assert(w_KERNEL32_GetQueuedCompletionStatus(port, &n, &key, &result, 0));
    assert(n == 31 && key == 17 && result == ov);
    w64_iocp_forget(file);
    assert(w_KERNEL32_CloseHandle((uint64_t)port) && w_KERNEL32_CloseHandle(e));
}

static void waits(void) {
    uint64_t e = w_KERNEL32_CreateEventExW(NULL, u"pending", 0, 0x1f0003);
    assert(e && (int32_t)e == (int64_t)e && !(e & 3));
    uint64_t other = w_KERNEL32_OpenEventW(0x1f0003, 0, u"pending");
    assert(other && other != e && (int32_t)other == (int64_t)other);
    void *timer = (void *)w_KERNEL32_CreateWaitableTimerExW(NULL, NULL, 0, 0);
    int64_t due = -10000;
    assert(w_KERNEL32_SetWaitableTimer(timer, &due, 0, NULL, NULL, 0));
    void *pair[] = {(void *)e, timer};
    assert(w_KERNEL32_SetEvent((void *)other));
    assert(!w_KERNEL32_WaitForMultipleObjects(2, pair, 1, 2000));
    assert(pair[0] == (void *)e && pair[1] == timer);
    assert(w64_wait1((void *)other, 0) == 258);
    assert(!w_KERNEL32_SignalObjectAndWait((void *)other, (void *)e, 0, 0));
    assert(!w_KERNEL32_SetWaitableTimer((void *)e, &due, 0, NULL, NULL, 0));
    assert(!w_KERNEL32_GetThreadId((void *)e));
    assert(!w_KERNEL32_CreateMutexW(NULL, 0, u"pending"));
    void *sem = (void *)w_KERNEL32_CreateSemaphoreW(NULL, 0, 2, NULL);
    assert(w_KERNEL32_SetEvent((void *)e));
    assert(!w_KERNEL32_SignalObjectAndWait(sem, (void *)e, 0, 0));
    assert(!w64_wait1(sem, 0));
    assert(w_KERNEL32_CloseHandle((uint64_t)sem));
    assert(w_KERNEL32_CloseHandle(other));
    assert(w_KERNEL32_CloseHandle((uint64_t)timer));
    pending = e;
    assert(w64_wait1((void *)e, 30) == 258 && !pending);
    assert(w64_wait1((void *)e, 0) == ~0u);
}

static void *churn(void *arg) {
    for (int i = 0; i < 3000; i++) {
        uint64_t h = w_KERNEL32_OpenEventA(0x1f0003, 0, "shared"), copy;
        assert(h && w_KERNEL32_DuplicateHandle(NULL, h, NULL, &copy, 0, 0, 3));
        assert(!w_KERNEL32_ResetEvent((void *)h));
        assert(w_KERNEL32_SetEvent((void *)copy));
        assert(!w64_wait1((void *)copy, 0));
        assert(w_KERNEL32_CloseHandle(copy));
    }
    return NULL;
}

int main(void) {
    /* Force wrap while the first ID is still occupied. */
    uint64_t first = w_KERNEL32_CreateEventA(NULL, 0, 0, NULL);
    g_next_event = 0x7ffffffc;
    uint64_t last = w_KERNEL32_CreateEventA(NULL, 0, 0, NULL);
    uint64_t next = w_KERNEL32_CreateEventA(NULL, 0, 0, NULL);
    assert(last == 0x7ffffffc && next == first + 4);
    assert(w_KERNEL32_CloseHandle(first) && w_KERNEL32_CloseHandle(last) && w_KERNEL32_CloseHandle(next));
    io_events();
    waits();
    uint64_t h = w_KERNEL32_CreateEventW(NULL, 1, 0, u"shared");
    pthread_t threads[4];
    for (int i = 0; i < 4; i++) assert(!pthread_create(&threads[i], NULL, churn, NULL));
    for (int i = 0; i < 4; i++) assert(!pthread_join(threads[i], NULL));
    assert(w_KERNEL32_CloseHandle(h));
    assert(!w_KERNEL32_OpenEventA(0, 0, "shared"));
    for (size_t i = 0; i < sizeof g_events / sizeof *g_events; i++) assert(!g_events[i]);
    return 0;
}
