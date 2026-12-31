// A Direct3D 12 shader that a Mac app was not built with is converted while the program runs (w64/d3d12_convert.h).
#include "../../w64/d3d11.m"
#undef NDEBUG
#include <assert.h>
id<MTLFence> pe2_present_fence; uint64_t w64_memory_limit(void) { return 0; }
static void unused(void) {}
void *w64_native_fn(const char *dll, const char *name) { return unused; }
void *w64_trace_method(const char *i, const char *m, void *f) { return f; }

/* probe <shader with its own root signature> or <shader> <root signature>. W64_LEARN_DIR says where to record, or HOME, which is the container in the sandbox */
int main(int argc, char **argv) { @autoreleasepool {
    if (!(g_dev = MTLCreateSystemDefaultDevice())) { puts("no GPU"); return 0; }
    if (!getenv("W64_LEARN_DIR")) { NSString *at = [NSHomeDirectory() stringByAppendingPathComponent:@"learn"]; [NSFileManager.defaultManager createDirectoryAtPath:at withIntermediateDirectories:YES attributes:nil error:nil]; setenv("W64_LEARN_DIR", at.fileSystemRepresentation, 1); }
    NSData *code = [NSData dataWithContentsOfFile:@(argv[1])]; assert(code.length);
    NSData *own = argc > 2 ? [NSData dataWithContentsOfFile:@(argv[2])] : code; assert(own.length);
    g12sc = @"/nowhere"; static t12 rs; rs.blob = (void *)own.bytes; rs.blobn = own.length; rs.hash = fnv(own.bytes, own.length); t12 *root = &rs;
    __block _Atomic int got = 0; uint64_t t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    dispatch_apply(8, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t i) { @autoreleasepool {
        id<MTLFunction> f = nil; NSDictionary *d = lib12("ps", code.bytes, code.length, root, 0, &f, 0); if (d && f && [d[@"EntryPoint"] isEqual:f.name]) got++; } });
    fprintf(stderr, "took %llu ms\n", (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1000000);
    NSMutableData *bad = [NSMutableData dataWithData:code]; memset((char *)bad.mutableBytes + 32, 0xff, bad.length - 32);
    for (int i = 0; i < 2; i++) { id<MTLFunction> f = nil; assert(!lib12("ps", bad.bytes, bad.length, root, 0, &f, 0)); }
    for (int i = 0; i < 100; i++) { char nm[20]; snprintf(nm, sizeof nm, "x%d", i % 90); missing12(nm, "DXBC", 4, ""); }
    printf("%d of 8\n", got); return 0; } }
