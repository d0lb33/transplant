/* What the textures and buffers of a Direct3D 11 game take, for the log: memory that nobody can name cannot be saved. W64_MEMORY_LIST=30
   writes it every 30 seconds: totals by use, then the largest, those of one description on one line. Off, it costs one test per object.
   Included by d3d11.m. */
struct listed { uint64_t k[2], bytes, away; uint32_t w, h, d, mips, arr, fmt, samples, bind, usage, n, idle; };
static pthread_mutex_t g_listm = PTHREAD_MUTEX_INITIALIZER; static obj **g_list; static uint32_t g_nlist, g_maxlist;
static int list_every(void) { static int s = -1; if (s < 0) { const char *e = getenv("W64_MEMORY_LIST"); s = e ? atoi(e) : 0; } return s; }
static void list_add(obj *o) { if (!list_every()) return;
    pthread_mutex_lock(&g_listm); if (g_nlist == g_maxlist && !(g_list = realloc(g_list, sizeof *g_list * (g_maxlist = g_maxlist ? 2 * g_maxlist : 4096)))) abort(); g_list[g_nlist++] = o; pthread_mutex_unlock(&g_listm); }
static void list_drop(obj *o) { if (!list_every() || (o->kind != K_TEX && o->kind != K_BUF)) return;
    pthread_mutex_lock(&g_listm); for (uint32_t i = g_nlist; i--;) if (g_list[i] == o) { g_list[i] = g_list[--g_nlist]; break; } pthread_mutex_unlock(&g_listm); }
static int larger(const void *a, const void *b) { uint64_t x = ((struct listed *)a)->bytes + ((struct listed *)a)->away, y = ((struct listed *)b)->bytes + ((struct listed *)b)->away; return x < y ? 1 : -(x > y); }
static void list_say(void) {      /* on the thread that uses the context, after a frame */
    static uint64_t at; int every = list_every(); if (!every) return; uint64_t t = clock_gettime_nsec_np(CLOCK_UPTIME_RAW); if (t - at < every * 1000000000ull) return; at = t;
    static const char *const use[] = {"textures only read", "textures drawn into", "textures shaders write", "staging", "buffers", "buffers in files"};
    struct { uint64_t b, n, away; } sum[6] = {0}, unused[6] = {0}; uint32_t n = 0; uint64_t small = 0;
    pthread_mutex_lock(&g_listm); pthread_mutex_lock(&g_parkm); struct listed *l = calloc(g_nlist + 1, sizeof *l);
    for (uint32_t i = 0; i < g_nlist; i++) { obj *o = g_list[i]; uint64_t b = o->tex ? o->tex.allocatedSize : 0, away = o->shelf ? each_level(o, nil, 0, nil) : 0; if (o->tiles) b = 0;      /* the log has those (tiles_say) */
        int file = o->kind == K_BUF && o->size >= 65536 && o->usage < 2 && !o->cpu && !(o->bind & 4); b += o->buf.allocatedSize + o->stg.allocatedSize;
        int u = o->kind == K_BUF ? file ? 5 : o->usage == 3 ? 3 : 4 : o->usage == 3 ? 3 : o->bind & 0x60 ? 1 : o->bind & 0x80 ? 2 : 0; sum[u].b += b; sum[u].n++; sum[u].away += away; int idle = o->kind == K_TEX && g_sec - o->seen > 10; if (idle) unused[u].b += b, unused[u].n++; if (b + away < 65536) { small += b; continue; }
        struct listed x = {.w = o->kind == K_BUF ? o->size : o->w, .h = o->kind == K_BUF ? 0 : o->h, .d = o->d, .mips = o->mips, .arr = o->arr, .fmt = o->fmt, .samples = o->samples, .bind = o->bind, .usage = o->usage};
        x.k[0] = (uint64_t)x.w << 32 | x.h << 8 | x.mips; x.k[1] = (uint64_t)x.fmt << 40 | (uint64_t)x.arr << 24 | x.d << 12 | x.usage << 10 | (x.bind & 1023); uint32_t j = n; if (n && x.h == 0) x.k[1] ^= 1ull << 60;
        for (uint32_t q = 0; q < n; q++) if (l[q].k[0] == x.k[0] && l[q].k[1] == x.k[1]) { j = q; break; } if (j == n) l[n++] = x; l[j].n++; l[j].bytes += b; l[j].away += away; l[j].idle += idle; }
    pthread_mutex_unlock(&g_parkm); pthread_mutex_unlock(&g_listm); qsort(l, n, sizeof *l, larger);
    fprintf(stderr, "d3d11: list: Metal counts %llu MB, ones below 64 KB are %llu MB\n", (unsigned long long)g_dev.currentAllocatedSize >> 20, small >> 20);
    for (int i = 0; i < 6; i++) fprintf(stderr, "d3d11: list: %s: %llu MB in %llu, %llu MB more in files; %llu MB in %llu unused for 10 s\n", use[i], sum[i].b >> 20, sum[i].n, sum[i].away >> 20, unused[i].b >> 20, unused[i].n);
    for (uint32_t i = 0; i < n && i < 70; i++) { struct listed *x = &l[i]; fprintf(stderr, "d3d11: list: %6.1f MB, %6.1f in files: %u of %ux%ux%u, %u levels, %u slices, format %u, samples %u, bind %x, usage %u, %u unused\n", x->bytes / 1048576., x->away / 1048576., x->n, x->w, x->h, x->d, x->mips, x->arr, x->fmt, x->samples, x->bind, x->usage, x->idle); }
    free(l); }
