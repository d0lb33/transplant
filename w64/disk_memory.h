/* Memory for a program's large blocks that the system may write to the disk (disk_memory.c). */
#ifndef W64_DISK_MEMORY_H
#define W64_DISK_MEMORY_H
#include <stdint.h>
#include <stdlib.h>
#define W64_BIG (16ull << 20)
/* n zeroed bytes, read and write: over what is mapped at `at`, or anywhere for 0. NULL, and nothing changed, if it cannot be done. */
void *w64_disk_memory(void *at, uint64_t n);
void *w64_disk_filled(uint64_t n);   /* the same anywhere, for what is used at once and as a whole, such as a buffer of the GPU */
/* the file alone, for whoever maps it only while it is in use: a descriptor to close, or -1 */
int w64_disk_file(uint64_t n);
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
/* A build puts the modules of a game 48 MB apart, so that they can grow, and most are small: Lawn Mowing Simulator 2 has ten gaps of 47 MB between
   them. The system fills its lowest addresses first, and no large block fits there, so what fits goes there as long as they have room.
   w64_gap_add: a..e is such a gap. w64_gap: the i-th, or 0. w64_gap_take: n bytes in one, mapped as mmap's arguments say, or 0. all: also in
   one that has room for 32 MB on a boundary of 32, which an engine's allocator wants most often (k32.c, va_home). */
#define W64_GAP_MOST (64ull << 20)
void w64_gap_add(uint64_t a, uint64_t e);
int w64_gap(int i, uint64_t *a, uint64_t *e);
void *w64_gap_take(uint64_t n, int prot, int tag, int all);
extern uint64_t w64_addresses_end;   /* 0, or a program gets nothing from there on (like_phone.h) */
void *w64_elsewhere(uint64_t n);
static inline void *w64_alloc(uint64_t n, int zero) {
    void *p = n >= W64_BIG ? w64_disk_alloc(n) : 0; if (p) return p;
    p = zero ? calloc(1, n ? n : 1) : malloc(n ? n : 1); if (!p || !w64_lent(p, n)) return p;
    free(p); return w64_elsewhere(n); }
void *w64_realloc(void *p, uint64_t n);
/* Free addresses fall apart into small pieces while a program runs: Satisfactory had 2.4 GB of them, none larger than 92 MB, and stopped when it
   asked for 153 MB. So one large piece is kept aside for a block that has no room anywhere else.
   w64_spare_keep: takes it, once; the bytes. w64_spare_take: n bytes of it on a 64 KB boundary, not accessible, or 0. w64_spare_in: p is in it.
   w64_unmap: munmap for a block that can be from it, or for a part of one that starts on 64 KB and reaches its end or 64 KB too. w64_spare_drop:
   lets go of it if nothing is in it. */
uint64_t w64_spare_keep(uint64_t n);
void *w64_spare_take(uint64_t n);
int w64_spare_in(const void *p);
int w64_unmap(void *p, uint64_t n);
uint64_t w64_spare_drop(void);
/* The system refused n bytes of its own, such as a texture: 1 if there is more room now, and it is worth another try. What the program never used
   of its reservations and stacks goes first, then the end of what is kept aside (w64_spare_lend, 0 if that is in use). Ask at most 4 times. */
int w64_make_room(uint64_t n);
int w64_few(void);   /* whether addresses are few here: an app on iOS */
int w64_spare_lend(uint64_t n);
uint64_t w64_spare_back(uint32_t s);   /* what the system got of it, s seconds ago or more, is kept aside again if it is free by now: the bytes */
#endif
