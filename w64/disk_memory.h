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
/* addresses: of the files for small blocks, what is free of that, and of the large blocks */
void w64_disk_use(uint64_t *all, uint64_t *left, uint64_t *big);
static inline void *w64_alloc(uint64_t n, int zero) { void *p = n >= W64_BIG ? w64_disk_alloc(n) : 0; return p ? p : zero ? calloc(1, n ? n : 1) : malloc(n ? n : 1); }
#endif
