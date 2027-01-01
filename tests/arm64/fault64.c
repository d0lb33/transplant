/* A fault in the middle of a loop inside __try: the handler must see the state at the faulting instruction (three
   stores done, the fourth faulting), and the __except block continues from there. Windows prints
   "access loop 103 10 11 12 0" (fault64.expect). Then one in front of which xmm6 to xmm9 and xmm15 were written and read
   and never stored: the exception's context has them ("registers 300 675 975 312 -375"). diff.sh compares each path's output with that file. */
__declspec(dllimport) void __stdcall ExitProcess(unsigned);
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
int main(void) {
    volatile int done = 0;
    __try { for (int i = 0; i < 5; i++) { poke(cell(i), 10 + i); done = i + 1; } } __except (_exception_code() == 0xc0000005 ? 1 : 0) { done += 100; }
    printf("access loop %d %d %d %d %d\n", done, g_cells[0], g_cells[1], g_cells[2], g_cells[3]);
    __try { registers(g_from, (volatile int *)0x1230); } __except (look(_exception_info())) { done++; }
    printf("registers %d %d %d %d %d\n", g_seen[0], g_seen[1], g_seen[2], g_seen[3], g_seen[4]);
    return 0;
}
void mainCRTStartup(void) { ExitProcess((unsigned)main()); }
