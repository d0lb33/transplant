/* The memory that root arguments are written to (own_room) is used again. A frame takes some dozens of these, each of 64 KB, and every one was made,
   added to what the GPU keeps resident and taken from it again. The GPU reads it by address, so nothing holds it: one goes back when the GPU is done
   with the list that it was for, or at once if that never ran. It is written before it is read, and needs no clearing. Part of d3d12.h. */
enum { SPARES = 256, SPARE_FRAMES = 300 };
static struct { id<MTLBuffer> b; long at; } g12spare[SPARES]; static int g12spares; static pthread_mutex_t g12sparemu = PTHREAD_MUTEX_INITIALIZER;      /* the last one that came is at the end */
/* takes the caller's reference over */
static void spare_give(id<MTLBuffer> b) { if (!b) return; pthread_mutex_lock(&g12sparemu); int keep = g12spares < SPARES; if (keep) { g12spare[g12spares].b = b; g12spare[g12spares++].at = g12frame; } pthread_mutex_unlock(&g12sparemu); if (!keep) { resident(b, 0); [b release]; } }
static id<MTLBuffer> spare_take(uint64_t n) { id<MTLBuffer> b = nil; pthread_mutex_lock(&g12sparemu);
    for (int i = g12spares; i-- && !b;) if (g12spare[i].b.length == n) { b = g12spare[i].b; memmove(g12spare + i, g12spare + i + 1, (--g12spares - i) * sizeof *g12spare); } pthread_mutex_unlock(&g12sparemu); return b; }
/* once a frame, from exhume: the ones that nobody has wanted for long go */
static void spare_turn(void) { pthread_mutex_lock(&g12sparemu); int n = 0; while (n < g12spares && g12frame - g12spare[n].at > SPARE_FRAMES) { resident(g12spare[n].b, 0); [g12spare[n++].b release]; } memmove(g12spare, g12spare + n, (g12spares -= n) * sizeof *g12spare); pthread_mutex_unlock(&g12sparemu); }
/* the rooms of a list */
static void spare_all(id<MTLBuffer> *b, uint32_t n) { for (uint32_t i = 0; i < n; i++) spare_give(b[i]); free(b); }
static void full_room12(lst *L) { if (L->room) { if (!(L->nrooms & (L->nrooms + 1)) && !(L->rooms = realloc(L->rooms, 2 * (L->nrooms + 1) * sizeof *L->rooms))) abort(); L->rooms[L->nrooms++] = L->room; } L->room = nil; L->roomat = 0; }
