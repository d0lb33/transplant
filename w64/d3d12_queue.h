/* When work is handed to Metal (part of d3d12.h).
   Every hand-over costs the processor the same, however little is in it. Unity copies small buffers on the copy queue some 14 times in every frame,
   each with a list of its own, two signals, and a wait on the direct queue, and then runs 45 lists at once: over 100 command buffers, handed over
   one by one. Here:
     - the lists of one call go together: Metal takes a row of command buffers at once if they are committed from the last to the first
     - a signal goes into the command buffer before it, if that one is still here, and the waits before a list into one
     - a list of the copy queue only notes what it copies from buffer to buffer. All of them go into one command buffer, until the queue has to wait for
       something or is handed over. A copy that overlaps one before it gets a pass of its own after that one. The signals come at the end
     - the copy queue keeps its work, and every queue its signals, until somebody can notice: work for another queue, a picture, a program that
       waits for a fence or keeps asking for its value, or HOLDS command buffers. A program may also wait on one queue for a value that another
       queue signals later. Nothing else may ever come after that signal, so it is handed over at once
   Nothing is kept past a picture, so what the GPU reads is still there (bury). */
enum { HOLDS = 64, ASKS = 4 };
static struct { id<MTLCommandBuffer> cb[HOLDS + 1]; int n; struct { t12 *f; uint64_t v; } wait[8]; int nwait; } g12held[3];
static pthread_mutex_t g12qm = PTHREAD_MUTEX_INITIALIZER; static _Atomic int g12nheld, g12asks;
static void fence_done(t12 *f, uint64_t v); static void setcommit(void); static void submit12(int k, id<MTLCommandBuffer> cb);
enum { ROW = 128, ROW_SIGNALS = 8 };
static struct { id<MTLCommandBuffer> cb; id<MTLBlitCommandEncoder> be; copy12 c[ROW]; int n; struct { t12 *f; uint64_t v; } sig[ROW_SIGNALS]; int nsig; } g12row;
static void end_row(void) { if (!g12row.be) return; [g12row.be updateFence:g12f[2]]; [g12row.be updateFence:g12w[2]]; [g12row.be endEncoding]; [g12row.be release]; g12row.be = nil; g12row.n = 0; }
static void signal_in12(id<MTLCommandBuffer> cb, t12 *f, uint64_t v) { [cb encodeSignalEvent:f->ev value:v]; [cb addCompletedHandler:^(id<MTLCommandBuffer> b) { fence_done(f, v); t_release(f); }]; }     /* takes a reference to f over */
static void close_row(void) { if (!g12row.cb) return; end_row(); for (int i = 0; i < g12row.nsig; i++) signal_in12(g12row.cb, g12row.sig[i].f, g12row.sig[i].v); g12row.nsig = 0; g12row.cb = nil; }
static int meets(id<MTLBuffer> a, uint64_t x, uint64_t n, id<MTLBuffer> b, uint64_t y, uint64_t m) { return a == b && x < y + m && y < x + n; }
/* what a list of the copy queue noted */
static void run_row(const copy12 *c, uint32_t n) { if (!n) return;
    if (!g12row.cb) { MTLCommandBufferDescriptor *d = [[MTLCommandBufferDescriptor new] autorelease]; d.retainedReferences = NO; id<MTLCommandBuffer> cb = [g12q[2] commandBufferWithDescriptor:d]; submit12(2, cb); g12row.cb = cb; }
    for (const copy12 *e = c + n; c < e; c++) { int apart = g12row.n == ROW;
        for (int i = 0; i < g12row.n && !apart; i++) { const copy12 *o = g12row.c + i; apart = meets(o->to, o->dof, o->n, c->to, c->dof, c->n) || meets(o->to, o->dof, o->n, c->from, c->so, c->n) || meets(o->from, o->so, o->n, c->to, c->dof, c->n); }
        if (apart) end_row();
        if (!g12row.be) { g12row.be = [[g12row.cb blitCommandEncoder] retain]; [g12row.be waitForFence:g12f[2]]; }
        [g12row.be copyFromBuffer:c->from sourceOffset:c->so toBuffer:c->to destinationOffset:c->dof size:c->n]; g12row.c[g12row.n++] = *c; } }
/* the signal that follows such lists. 0: there is none to wait with it */
static int signal_row(t12 *f, uint64_t v) { if (!g12row.cb) return 0;
    for (int i = 0; i < g12row.nsig; i++) if (g12row.sig[i].f == f) { if (v < g12row.sig[i].v) return 0; g12row.sig[i].v = v; return 1; }
    if (g12row.nsig == ROW_SIGNALS) return 0; t_addref(f); g12row.sig[g12row.nsig].f = f; g12row.sig[g12row.nsig++].v = v; return 1; }
static void hand12(int k) { if (k == 2) close_row(); int n = g12held[k].n; if (!n) return; id<MTLCommandBuffer> *c = g12held[k].cb; if (n > 1) for (int i = 0; i < n; i++) [c[i] enqueue];
    for (int i = n; i--;) { [c[i] commit]; [c[i] release]; c[i] = nil; } g12nheld -= n; g12held[k].n = 0; }
static void hand_over12(void) { int any = 0; for (int k = 0; k < 3; k++) any |= g12held[k].n; if (any) setcommit(); for (int k = 3; k--;) hand12(k); }
/* what the work of queue k may wait for */
static void hand_others12(int k) { int any = 0; for (int i = 0; i < 3; i++) any |= i != k && g12held[i].n; if (!any) return; setcommit(); for (int i = 3; i--;) if (i != k) hand12(i); }
static void keep_cb12(int k, id<MTLCommandBuffer> cb) { if (k == 2) close_row(); if (g12held[k].n == HOLDS) { setcommit(); hand12(k); } g12held[k].cb[g12held[k].n++] = [cb retain]; g12nheld++; g12asks = 0; }
/* somebody waits for this value: a signal is handed over at once until it is there */
static void wanted12(t12 *f, uint64_t v) { uint64_t w = f->asked; while (w < v && !atomic_compare_exchange_weak(&f->asked, &w, v)) {} }
/* the waits that the program asked for before the next work of this queue */
static void waits_in12(int k) { int n = g12held[k].nwait; if (!n) return; g12held[k].nwait = 0; id<MTLCommandBuffer> cb = nil;
    for (int i = 0; i < n; i++) { t12 *f = g12held[k].wait[i].f; uint64_t v = g12held[k].wait[i].v; if (f->ev.signaledValue < v) { if (f->given < v) wanted12(f, v); if (!cb) cb = [g12q[k] commandBuffer]; [cb encodeWaitForEvent:f->ev value:v]; } t_release(f); }
    if (cb) keep_cb12(k, cb); }
static void wait_on12(int k, t12 *f, uint64_t v) { for (int i = 0; i < g12held[k].nwait; i++) if (g12held[k].wait[i].f == f) { if (v > g12held[k].wait[i].v) g12held[k].wait[i].v = v; return; }
    if (g12held[k].nwait == 8) waits_in12(k); int i = g12held[k].nwait++; t_addref(f); g12held[k].wait[i].f = f; g12held[k].wait[i].v = v; }
/* a program that waits for this fence, or has asked for it several times with nothing new in between */
static void asked12(t12 *f) { if (!g12nheld) return; pthread_mutex_lock(&g12qm); hand_over12(); pthread_mutex_unlock(&g12qm); }
