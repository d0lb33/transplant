/* A fault in the middle of a loop inside __try: the handler must see the state at the faulting instruction (three
   stores done, the fourth faulting), and the __except block continues from there. Windows prints
   "access loop 103 10 11 12 0" (fault64.expect). Then one in front of which xmm6 to xmm9 and xmm15 were written and read
   and never stored: the exception's context has them ("registers 300 675 975 312 -375"). Then an int3, a ud2, a division by zero and one whose
   result is too large: each is an exception at its own address, with the registers as they were. Last a locked instruction at an odd
   address that is not there: the lock it runs under is free again for the next one, here and on another thread. diff.sh compares each path's output with that file. */
__declspec(dllimport) void __stdcall ExitProcess(unsigned);
__declspec(dllimport) void *__stdcall CreateThread(void *, unsigned long long, unsigned long (__stdcall *)(void *), void *, unsigned long, unsigned long *);
__declspec(dllimport) unsigned long __stdcall WaitForSingleObject(void *, unsigned long);
int printf(const char *, ...);
unsigned long _exception_code(void);
static int g_cells[4];
__attribute__((noinline)) static volatile int *cell(int i) { return i == 3 ? (volatile int *)0x1230 : &g_cells[i < 3 ? i : 3]; }
__attribute__((noinline)) static void poke(volatile int *p, int v) { *p = v; }
typedef struct { void *record; unsigned char *context; } pointers;
void *_exception_info(void);
int _fltused;
static const double g_from[2] = {1.5, 2.25}; static int g_seen[5];
static int look(const pointers *p) { static const int at[5] = {6, 7, 8, 9, 15}; for (int k = 0; k < 5; k++) g_seen[k] = (int)(*(const double *)(p->context + 0x1a0 + 16 * at[k]) * 100); return 1; }
__attribute__((naked, noinline)) static void registers(const double *from, volatile int *bad) {
    __asm__("movsd (%rcx), %xmm6\n addsd %xmm6, %xmm6\n movsd 8(%rcx), %xmm7\n mulsd %xmm6, %xmm7\n movapd %xmm7, %xmm8\n addsd %xmm6, %xmm8\n"
            "movapd %xmm8, %xmm9\n sqrtsd %xmm9, %xmm9\n movapd %xmm6, %xmm15\n subsd %xmm7, %xmm15\n movl $1, (%rdx)\n ret"); }
/* rcx: which; r10 and xmm15 hold something when it stops, and r9 is where */
__attribute__((naked, noinline)) static void stops(int which) {
    __asm__("movl $77, %r10d\n movl $5, %eax\n cvtsi2sd %eax, %xmm15\n cmpl $1, %ecx\n je 1f\n cmpl $2, %ecx\n je 2f\n cmpl $3, %ecx\n je 3f\n"
            "leaq 9f(%rip), %r9\n 9: int3\n jmp 4f\n 1: leaq 9f(%rip), %r9\n 9: ud2\n"
            "2: xorl %r8d, %r8d\n xorl %edx, %edx\n leaq 9f(%rip), %r9\n 9: divl %r8d\n jmp 4f\n"
            "3: movl $-1, %r8d\n movl $0x80000000, %eax\n cltd\n leaq 9f(%rip), %r9\n 9: idivl %r8d\n 4: ret"); }
static int g_code, g_r10, g_x15, g_place;
static int stopped(const pointers *p) {
    const unsigned long long *r = (const unsigned long long *)(p->context + 0x78);      /* rax rcx rdx rbx rsp rbp rsi rdi r8 r9 ... rip */
    g_code = *(const int *)p->record; g_r10 = (int)r[10]; g_x15 = (int)*(const double *)(p->context + 0x1a0 + 16 * 15); g_place = r[9] == r[16]; return 1; }
static int g_odd[4];
__attribute__((noinline)) static void add(volatile int *p) { __asm__ volatile("lock addl $5, %0" : "+m"(*p)); }
static unsigned long __stdcall other(void *p) { add((volatile int *)((char *)p + 1)); return 0; }
int main(void) {
    volatile int done = 0;
    __try { for (int i = 0; i < 5; i++) { poke(cell(i), 10 + i); done = i + 1; } } __except (_exception_code() == 0xc0000005 ? 1 : 0) { done += 100; }
    printf("access loop %d %d %d %d %d\n", done, g_cells[0], g_cells[1], g_cells[2], g_cells[3]);
    __try { registers(g_from, (volatile int *)0x1230); } __except (look(_exception_info())) { done++; }
    printf("registers %d %d %d %d %d\n", g_seen[0], g_seen[1], g_seen[2], g_seen[3], g_seen[4]);
    for (int k = 0; k < 4; k++) { __try { stops(k); } __except (stopped(_exception_info())) { printf("stop %d: %08x r10 %d xmm15 %d at its address %d\n", k, g_code, g_r10, g_x15, g_place); } }
    __try { add((volatile int *)0x1231); } __except (_exception_code() == 0xc0000005 ? 1 : 0) { done++; }
    add((volatile int *)((char *)g_odd + 1)); void *t = CreateThread(0, 0, other, g_odd, 0, 0); unsigned long w = WaitForSingleObject(t, 5000);
    printf("lock %d %d %lu\n", done, g_odd[0] >> 8, w);
    return 0;
}
void mainCRTStartup(void) { ExitProcess((unsigned)main()); }
