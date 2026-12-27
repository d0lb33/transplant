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
static inline void *w64_alloc(uint64_t n, int zero) { void *p = n >= W64_BIG ? w64_disk_alloc(n) : 0; return p ? p : zero ? calloc(1, n ? n : 1) : malloc(n ? n : 1); }
#endif
