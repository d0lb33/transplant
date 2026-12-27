/* InterlockedPushEntrySList and the calls beside it, as a program of either size uses them. slists.inc holds the lines
   of runtime/sys_more.c (32-bit) or w64/gap.c (64-bit). A `word` is an address in the program. */
#include <assert.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
static _Alignas(16) char memory[4096];
#ifdef GUEST32
typedef uint32_t word;
#define P(x) ((void *)(memory + (x)))
#define NATIVE(dll, n, c) static uint32_t n(uint32_t *a)
#include "slists.inc"
#define push(h, e) InterlockedPushEntrySList((word[]){h, e})
#define pop(h) InterlockedPopEntrySList((word[]){h})
#define flush(h) InterlockedFlushSList((word[]){h})
#define depth(h) QueryDepthSList((word[]){h})
#define clear(h) InitializeSListHead((word[]){h})
#define AT(x) ((word)(x))
#else
typedef uint64_t word;
#define K(n, r, ...) static r n(__VA_ARGS__)
#include "slists.inc"
#define push(h, e) (word)InterlockedPushEntrySList((void *)(h), (void *)(e))
#define pop(h) (word)InterlockedPopEntrySList((void *)(h))
#define flush(h) (word)InterlockedFlushSList((void *)(h))
#define depth(h) QueryDepthSList((void *)(h))
#define clear(h) InitializeSListHead((void *)(h))
#define AT(x) ((word)(memory + (x)))
#endif
#define HEAD AT(16)
#define LIST AT(32)
#define E(i) AT(64 + 16 * (i))
static void *moves(void *x) {
    for (int i = 0; i < 20000; i++) { word e = pop(HEAD); assert(e); push(LIST, e); e = pop(LIST); assert(e); push(HEAD, e); }
    return 0;
}
int main(void) {
    memset(memory, 0xff, sizeof memory); clear(HEAD); clear(LIST);
    assert(depth(HEAD) == 0 && !pop(HEAD) && !flush(HEAD) && depth(HEAD) == 0);
    assert(!push(HEAD, E(0)) && depth(HEAD) == 1);                    /* a program reads its messages only when it sees this */
    assert(push(HEAD, E(1)) == E(0) && depth(HEAD) == 2);
    assert(pop(HEAD) == E(1) && depth(HEAD) == 1);
    push(HEAD, E(2)); assert(flush(HEAD) == E(2) && depth(HEAD) == 0 && !pop(HEAD));
    for (int i = 0; i < 16; i++) push(HEAD, E(i));
    pthread_t t[4];
    for (int i = 0; i < 4; i++) pthread_create(t + i, 0, moves, 0);
    for (int i = 0; i < 4; i++) pthread_join(t[i], 0);
    assert(depth(HEAD) == 16 && depth(LIST) == 0);
    int n = 0; while (pop(HEAD)) n++;
    assert(n == 16 && depth(HEAD) == 0);
    puts("passed"); return 0;
}
