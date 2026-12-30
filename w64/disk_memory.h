/* Memory for a program's large blocks that the system may write to the disk (disk_memory.c). */
#ifndef W64_DISK_MEMORY_H
#define W64_DISK_MEMORY_H
#include <stdint.h>
#include <stdlib.h>
#define W64_BIG (16ull << 20)
/* n zeroed bytes, read and write: over what is mapped at `at`, or anywhere for 0. NULL, and nothing changed, if it cannot be done. */
void *w64_disk_memory(void *at, uint64_t n);
/* the same as an allocation: free, realloc and malloc_size take it. NULL if it cannot be done. */
void *w64_disk_alloc(uint64_t n);
/* the same for the many small ones: n < W64_BIG zeroed bytes on a 64 KB boundary, read and write. NULL if it cannot be done.
   w64_pages_give takes back exactly what was given, whatever was mapped over it since, or answers 0 when it is not from here. */
void *w64_pages_take(uint64_t n);
int w64_pages_give(void *p, uint64_t n);
/* the same for what is committed inside a reservation of the program: k pieces of 64 KB, zeroed and not accessible yet, over what is mapped
   at `at`. The first one's name, and the others follow it; 0, and nothing in them, if it cannot be done. w64_sheet_give takes one back that is
   no longer mapped. w64_sheet_use: what the files hold, and how much of it is free. */
uint32_t w64_sheet_take(void *at, int k);
void w64_sheet_give(uint32_t name);
void w64_sheet_use(uint64_t *all, uint64_t *left);
/* the same for the heap of a runtime with a garbage collector: n zeroed bytes, whole host pages, that are never given back. NULL if it cannot
   be done. w64_heap_again makes a part accessible again that the runtime mapped over with nothing, with undefined contents: 0 if it cannot. */
void *w64_heap_take(size_t n);
int w64_heap_again(void *at, size_t n);
uint64_t w64_heap_use(void);
/* addresses: of the files for small blocks, what is free of that, and of the large blocks */
void w64_disk_use(uint64_t *all, uint64_t *left, uint64_t *big);
/* A program can tell its own blocks by their address: Unreal takes every object inside a 512 MB reservation for one that is never deleted.
   So a part of a reservation that was given back (k32.c, va_lend) holds what the program does not see, never a block that it gets. All of
   its allocations come from here for that.
   w64_lend: from..to is given back; to names it, from == to ends it. 0 if there is no room to remember it.
   w64_lent: the end of such a part that p..p+n touches, or 0. w64_map: n bytes outside of them, not accessible; hint and tag are mmap's.
   w64_elsewhere: n zeroed bytes outside of them that free, realloc and malloc_size take, on a boundary of n rounded up to a power of two (16 KB at most). */
int w64_lend(uint64_t from, uint64_t to);
uint64_t w64_lent(const void *p, uint64_t n);
void *w64_map(uint64_t hint, uint64_t n, int tag);
void *w64_elsewhere(uint64_t n);
static inline void *w64_alloc(uint64_t n, int zero) {
    void *p = n >= W64_BIG ? w64_disk_alloc(n) : 0; if (p) return p;
    p = zero ? calloc(1, n ? n : 1) : malloc(n ? n : 1); if (!p || !w64_lent(p, n)) return p;
    free(p); return w64_elsewhere(n); }
void *w64_realloc(void *p, uint64_t n);
#endif
