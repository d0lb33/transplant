/* Compute shaders of the Direct3D 11 layer (w64/d3d11.m), and the vertex and hull shaders of tessellated draws, which run as such.
   Metal takes 5 to 800 ms for a new one and then keeps the result on disk: making the same one again, in this run or a later one, takes
   a tenth of a millisecond. What a dispatch writes may be read much later, so none can be left out as a draw can (may_skip). So all in
   the app's library are made on other threads from the start, only for Metal to keep; one the program creates is started at once,
   without the program waiting; and a dispatch waits only when Metal is not done with its shader by then. */
static pthread_mutex_t g_kernm = PTHREAD_MUTEX_INITIALIZER; static pthread_cond_t g_kernc = PTHREAD_COND_INITIALIZER;
static NSMutableSet *g_kern;       /* the names of those the program created that are being made */
static void kernel_keep(id<MTLFunction> f) { [[g_dev newComputePipelineStateWithFunction:f error:nil] release]; }
static void kernels_ahead(void) {      /* with the program's first shader: one that uses Direct3D 12 needs none of these */
    static dispatch_once_t once; dispatch_once(&once, ^{
        NSMutableArray *todo = [NSMutableArray new]; for (NSString *k in g_bind) if ([k hasPrefix:@"cs_"] || [k hasPrefix:@"hs_"] || [k containsString:@"__hs_"]) [todo addObject:k];
        if (!todo.count) { [todo release]; return; }
        double t0 = CACurrentMediaTime(); static _Atomic uint32_t next; dispatch_group_t grp = dispatch_group_create(); dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_UTILITY, 0);
        for (int w = 0; w < 2; w++) dispatch_group_async(grp, q, ^{      /* few and of low priority: the program loads at the same time */
            for (uint32_t i; (i = next++) < todo.count;) @autoreleasepool { id<MTLFunction> f = [[g_lib newFunctionWithName:todo[i]] autorelease]; if (f) kernel_keep(f); } });
        dispatch_group_notify(grp, q, ^{ fprintf(stderr, "d3d11: %lu compute shaders ready after %.1f s\n", (unsigned long)todo.count, CACurrentMediaTime() - t0); [todo release]; });
        dispatch_release(grp); }); }
static void kernel_ahead(obj *o) {
    static NSOperationQueue *q; id<MTLFunction> f = o->fn; NSString *k = [NSString stringWithUTF8String:o->name]; if (!f) return;
    pthread_mutex_lock(&g_kernm); if (!g_kern) { g_kern = [NSMutableSet new]; q = [NSOperationQueue new]; q.maxConcurrentOperationCount = MAX(2, (NSInteger)NSProcessInfo.processInfo.activeProcessorCount / 2); q.qualityOfService = NSQualityOfServiceUserInitiated; } pthread_mutex_unlock(&g_kernm);
    [q addOperationWithBlock:^{ @autoreleasepool {
        pthread_mutex_lock(&g_kernm); int mine = ![g_kern containsObject:k]; if (mine) [g_kern addObject:k]; pthread_mutex_unlock(&g_kernm); if (!mine) return;
        kernel_keep(f);
        pthread_mutex_lock(&g_kernm); [g_kern removeObject:k]; pthread_cond_broadcast(&g_kernc); pthread_mutex_unlock(&g_kernm); } }]; }
/* o->cps, for a dispatch. One still in the queue is made here: the others there are not in its way. */
static int kernel(obj *o) {
    if (o->cps) return 1; if (!o->fn || o->asked == 2) return 0;
    double t = CACurrentMediaTime(); NSString *k = [NSString stringWithUTF8String:o->name]; NSError *e = nil;
    pthread_mutex_lock(&g_kernm); while ([g_kern containsObject:k]) pthread_cond_wait(&g_kernc, &g_kernm); pthread_mutex_unlock(&g_kernm);
    o->cps = [g_dev newComputePipelineStateWithFunction:o->fn error:&e]; if (!o->cps) { o->asked = 2; fprintf(stderr, "d3d11: %s: %s\n", o->name, e.localizedDescription.UTF8String); return 0; }
    t = 1e3 * (CACurrentMediaTime() - t); if (t >= 2) fprintf(stderr, "d3d11: the program waited %.0f ms for %s\n", t, o->name);
    return 1; }
