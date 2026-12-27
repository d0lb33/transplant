/* tests/mac64 jt1 (batch 5): a program with a JIT and a fallback. It asks for executable memory (MAP_JIT) and, given
   it, generates a function for its own processor and calls it; refused (as DAISY refuses it, like a Mac with the
   hardened runtime and no JIT entitlement), it computes the same thing in its fallback path. stdout is the same
   either way; which path ran goes to stderr. */
#include <libkern/OSCacheControl.h>
#include <pthread.h>
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
static int fallback(int x) { return x * 2 + 42; }
int main(void) {
    int (*f)(int) = fallback;
    void *m = mmap(0, 16384, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_PRIVATE | MAP_ANON | MAP_JIT, -1, 0);
    if (m != MAP_FAILED) {
#if defined(__x86_64__)
        static const unsigned char code[] = {0x8d, 0x44, 0x3f, 0x2a, 0xc3};          /* lea eax, [rdi + rdi + 42]; ret */
        memcpy(m, code, sizeof code);
#else
        static const unsigned code[] = {0x0b000000 | 0 << 16 | 0 << 5 | 0, 0x1100a800, 0xd65f03c0};   /* add w0, w0, w0; add w0, w0, #42; ret */
        pthread_jit_write_protect_np(0); memcpy(m, code, sizeof code); pthread_jit_write_protect_np(1);
        sys_icache_invalidate(m, sizeof code);
#endif
        f = (int (*)(int))m;
        fprintf(stderr, "jt1: generated code\n");
    } else fprintf(stderr, "jt1: no executable memory: the fallback path\n");
    /* an older LuaJIT's way: plain memory within a branch of its code, made executable later. It has a fallback only for the first */
    enum { SOME = 256 << 10 };
    uintptr_t near = (uintptr_t)main & ~(uintptr_t)0xffff; int can = 1;
    for (int i = 1; i <= 32; i++) {
        char *p = mmap((char *)near + i * 0x1000000l, SOME, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
        if (p == MAP_FAILED) continue;
        memset(p, 1, SOME);
        long away = (long)((uintptr_t)p - near); int beside = away < 0x40000000 && away > -0x40000000;
#if defined(__x86_64__)
        if (beside) can = !mprotect(p, SOME, PROT_READ | PROT_EXEC);
#endif
        munmap(p, SOME);
        if (beside) break;
    }
    printf("beside: %s\n", can ? "goes on" : "restricted kernel?");
    /* LuaJIT's today: anywhere, in its own size. Without it, it goes on */
    static const char *volatile text = "runtime code generation failed, restricted kernel?"; can = *text == 'r';
    char *q = mmap(0, 65536, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0), *heap = mmap(0, 131072, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
#if defined(__x86_64__)
    if (q != MAP_FAILED) can = !mprotect(q, 65536, PROT_READ | PROT_EXEC);
#endif
    printf("anywhere: %s, its heap: %s\n", can ? "goes on" : text, heap != MAP_FAILED ? "there" : "refused");
    int s = 0; for (int i = 0; i < 100; i++) s += f(i);
    printf("sum %d\n", s);
    return 0;
}
