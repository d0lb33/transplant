/* Freestanding Win64 smoke test. Only the Windows ABI is needed, no game files. */
typedef unsigned U;
typedef unsigned long long Token;
typedef int (*Method)(void *, ...);
typedef Method **Device;
__declspec(dllimport) int CoGetContextToken(Token *);
__declspec(dllimport) int D3D11CreateDevice(void *, U, void *, U, const U *, U, U, Device *, U *, void **);
__declspec(dllimport) void ExitProcess(U);

__declspec(dllimport) void *CreateThread(void *, Token, U (*)(void *), void *, U, U *);
__declspec(dllimport) U SuspendThread(void *);
__declspec(dllimport) U ResumeThread(void *);
__declspec(dllimport) int GetThreadContext(void *, void *);
__declspec(dllimport) void Sleep(U);
static volatile U phase;
static U worker(void *arg) {
    phase = 1;
    while (phase == 1) Sleep(1);
    return 0;
}

__declspec(dllimport) int ClipCursor(const int *);
__declspec(dllimport) int GetClipCursor(int *);

static void check_clip(void) {
    int screen[4], got[4], box[4] = {12, 34, 412, 234};
    if (!GetClipCursor(screen) || !ClipCursor(box) || !GetClipCursor(got)) ExitProcess(61);
    for (U i = 0; i < 4; i++) if (got[i] != box[i]) ExitProcess(62);
    box[2] = 13;
    box[3] = 35;
    if (!ClipCursor(box) || !GetClipCursor(got) || got[2] != 13 || got[3] != 35) ExitProcess(63);
    if (!ClipCursor(0) || !GetClipCursor(got)) ExitProcess(64);
    for (U i = 0; i < 4; i++) if (got[i] != screen[i]) ExitProcess(65);
}

__declspec(dllimport) void *CreateEventW(void *, int, int, void *);
__declspec(dllimport) void *CreateEventExA(void *, const char *, U, U);
__declspec(dllimport) void *OpenEventA(U, int, const char *);
__declspec(dllimport) int DuplicateHandle(void *, void *, void *, void **, U, int, U);
__declspec(dllimport) int CloseHandle(void *);
__declspec(dllimport) U GetLastError(void);
__declspec(dllimport) void *CreateSemaphoreW(void *, int, int, void *);
__declspec(dllimport) void *CreateMutexW(void *, int, void *);
__declspec(dllimport) int SetEvent(void *);
__declspec(dllimport) int ResetEvent(void *);
__declspec(dllimport) int ReleaseMutex(void *);
__declspec(dllimport) int ReleaseSemaphore(void *, int, int *);
__declspec(dllimport) U WaitForSingleObject(void *, U);
__declspec(dllimport) U WaitForMultipleObjects(U, void **, int, U);

/* Crashpad passes event handles through signed 32-bit fields. */
static void check_event(void *h) {
    if (!h || (Token)h != (Token)(int)(Token)h || ((Token)h & 3)) ExitProcess(81);
}
static void check_event_handles(void) {
    void *self = (void *)-1, *copy = 0, *moved = 0;
    void *h = CreateEventW(0, 0, 0, 0);
    check_event(h);
    if (!DuplicateHandle(self, h, self, &copy, 0, 1, 2)) ExitProcess(82);
    check_event(copy);
    if (copy == h || !SetEvent(h) || !CloseHandle(h) || WaitForSingleObject(copy, 0)) ExitProcess(83);
    if (SetEvent(h) || GetLastError() != 6 || WaitForSingleObject(copy, 0) != 258) ExitProcess(84);
    if (!DuplicateHandle(self, copy, self, &moved, 0, 0, 3)) ExitProcess(85);
    check_event(moved);
    if (WaitForSingleObject(copy, 0) != ~0u || !SetEvent(moved) || !CloseHandle(moved)) ExitProcess(86);

    const char *name = "Local\\event-test";
    h = CreateEventExA(0, name, 3, 0x1f0003);
    check_event(h);
    copy = OpenEventA(0x1f0003, 0, name);
    check_event(copy);
    if (h == copy || WaitForSingleObject(h, 0) || WaitForSingleObject(copy, 0)) ExitProcess(87);
    if (!ResetEvent(copy) || WaitForSingleObject(h, 0) != 258 || !CloseHandle(h)) ExitProcess(88);
    moved = CreateEventExA(0, name, 0, 0x1f0003);
    if (!moved || GetLastError() != 183 || !SetEvent(moved) || WaitForSingleObject(copy, 0)) ExitProcess(89);
    if (!CloseHandle(moved) || !CloseHandle(copy) || OpenEventA(0x1f0003, 0, name)) ExitProcess(90);
}

static void *queue, *start, *ready, *finished;
static U wait_worker(void *unused) {
    ReleaseSemaphore(ready, 1, 0);
    if (WaitForSingleObject(start, 3000)) ExitProcess(71);
    if (WaitForSingleObject(queue, 3000)) ExitProcess(72);
    ReleaseSemaphore(finished, 1, 0);
    return 0;
}
static U post_worker(void *event) {
    Sleep(15);
    SetEvent(event);
    return 0;
}

static void check_waits(void) {
    void *workers[4];
    queue = CreateSemaphoreW(0, 0, 4, 0);
    ready = CreateSemaphoreW(0, 0, 4, 0);
    finished = CreateSemaphoreW(0, 0, 4, 0);
    start = CreateEventW(0, 1, 0, 0);
    for (U i = 0; i < 4; i++) workers[i] = CreateThread(0, 0, wait_worker, 0, 0, 0);
    for (U i = 0; i < 4; i++) if (WaitForSingleObject(ready, 3000)) ExitProcess(73);
    SetEvent(start);
    ReleaseSemaphore(queue, 1, 0);
    if (WaitForSingleObject(finished, 3000) || WaitForSingleObject(finished, 0) != 258) ExitProcess(74);
    ReleaseSemaphore(queue, 3, 0);
    if (WaitForMultipleObjects(4, workers, 1, 3000)) ExitProcess(75);
    for (U i = 0; i < 3; i++) if (WaitForSingleObject(finished, 0)) ExitProcess(76);
    ResetEvent(start);
    void *pair[2] = {start, CreateEventW(0, 0, 0, 0)};
    CreateThread(0, 0, post_worker, pair[1], 0, 0);
    if (WaitForMultipleObjects(2, pair, 0, 3000) != 1 || WaitForSingleObject(pair[1], 0) != 258) ExitProcess(77);
    void *lock = CreateMutexW(0, 1, 0);
    if (WaitForSingleObject(lock, 0) || !ReleaseMutex(lock) || !ReleaseMutex(lock)) ExitProcess(78);
}

void entry(void) {
    check_event_handles();
    check_waits();
    check_clip();
    volatile Token in = 0x123456789abcdef0ULL, out = 0;
    __asm__ volatile("movq %1, %%mm1; movq %%mm1, %0; emms" : "=m"(out) : "m"(in) : "mm1");
    if (out != in) ExitProcess(51);
    void *thread = CreateThread(0, 0, worker, 0, 0, 0);
    if (!thread) ExitProcess(52);
    for (U j = 0; !phase && j < 2000; ++j) Sleep(1);
    if (!phase || SuspendThread(thread) != 0) ExitProcess(53);
    __declspec(align(16)) Token context[0x4d0/8];
    context[0x30/8] = 0x100003;
    int ok = GetThreadContext(thread, context);
    phase = 2;
    if (ResumeThread(thread) != 1) ExitProcess(54);
    if (!ok || !context[0x98/8]) ExitProcess(55);

    Token t = 0;
    /* Before CoInitialize, success with a null token would crash COM consumers. */
    if (CoGetContextToken(&t) >= 0 && !t) ExitProcess(11);
    Device d = 0;
    void *ctx = 0;
    U level = 0;
    if (D3D11CreateDevice(0, 1, 0, 0, 0, 0, 7, &d, &level, &ctx) < 0 || !d) ExitProcess(12);
    const U formats[] = {10, 41, 54, 61}; /* RGBA16F, R32F, R16F, R8 UNORM */
    for (U i = 0; i < sizeof formats / sizeof formats[0]; ++i) {
        U fmt = formats[i], flags = 0;
        if ((*d)[29](d, fmt, &flags) < 0 || !(flags & 0x02000000)) ExitProcess(20 + i);
        U tex[] = {32, 32, 1, 16, fmt, 1, 0, 0, 0x88, 0, 0};
        void *r = 0;
        if ((*d)[5](d, tex, (void *)0, &r) < 0 || !r) ExitProcess(30 + i);
        for (U first = 0; first <= 8; first += 8) {
            U view[] = {fmt, 5, 0, first, ~0u}; /* TEXTURE2DARRAY, remaining slices */
            void *uav = 0;
            if ((*d)[8](d, r, view, &uav) < 0 || !uav) ExitProcess(40 + i);
            (*((Method **)uav))[2](uav);
        }
        (*((Method **)r))[2](r);
    }
    ExitProcess(0);
}
