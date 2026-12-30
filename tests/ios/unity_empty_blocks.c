// Unity's C# heap gives empty blocks back at a full collection (tools/unity_patches/unity-2022.3-mbe/34), and with argv[2] it is in
// files (35), which do not count against the limit of iOS. argv[1]: the ARM64 runtime of a build.
#undef NDEBUG
#include <assert.h>
#include <dlfcn.h>
#include <mach/mach.h>
#include <stdio.h>
#include <string.h>
#include "../../w64/disk_memory.h"
#define MB (1ull << 20)
#define F(r, n, ...) r (*n)(__VA_ARGS__) = (r (*)(__VA_ARGS__))dlsym(lib, #n); assert(n)
static uint64_t used(void) { task_vm_info_data_t v = {0}; mach_msg_type_number_t n = TASK_VM_INFO_COUNT; task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&v, &n); return v.phys_footprint / MB; }
static void *volatile *keep;   /* where the collector looks: it does not know this program's own data */
__attribute__((noinline)) static void fill(void *(*get)(size_t)) { for (int i = 0; i < 64; i++) { keep[i] = get(4 * MB); assert(keep[i]); memset(keep[i], 7, 4 * MB); } }
int main(int argc, char **argv) {
    void *lib = dlopen(argv[1], RTLD_NOW); if (!lib) { puts(dlerror()); return 2; }
    F(void, GC_init, void); F(void *, GC_malloc_atomic, size_t); F(void, GC_gcollect, void); F(size_t, GC_get_unmapped_bytes, void); F(void, GC_set_force_unmap_on_gcollect, int); F(void *, GC_malloc_uncollectable, size_t);
    if (argc > 2) { F(void, GC_set_disk_memory, void *(*)(size_t), int (*)(void *, size_t)); GC_set_disk_memory(w64_heap_take, w64_heap_again); }
    uint64_t start = used(); GC_init(); keep = GC_malloc_uncollectable(64 * sizeof *keep); assert(keep); fill(GC_malloc_atomic); GC_gcollect(); uint64_t full = used(); assert(GC_get_unmapped_bytes() < 64 * MB);
    for (int i = 1; i < 64; i++) keep[i] = 0;
    GC_set_force_unmap_on_gcollect(0); GC_gcollect(); assert(GC_get_unmapped_bytes() < 64 * MB);   /* a collection that does not ask for it keeps them */
    GC_set_force_unmap_on_gcollect(1); GC_gcollect(); assert(GC_get_unmapped_bytes() > 200 * MB);
    if (argc > 2) assert(w64_heap_use() > 250 * MB && full < start + 40); else assert(used() + 200 < full);
    for (uint64_t i = 0; i < 4 * MB; i += 4096) assert(((uint8_t *)keep[0])[i] == 7);
    fill(GC_malloc_atomic); GC_gcollect(); for (int i = 0; i < 64; i++) assert(((uint8_t *)keep[i])[4 * MB - 1] == 7);
    for (int r = 0; r < 20; r++) { for (int i = r % 3; i < 64; i += 3) keep[i] = 0; GC_gcollect(); for (int i = r % 3; i < 64; i += 3) { keep[i] = GC_malloc_atomic((1 + i % 5) * MB); memset(keep[i], i, (1 + i % 5) * MB); } }
    for (int i = 0; i < 64; i++) { uint8_t *p = keep[i]; for (uint64_t k = 0; k < MB; k += 4096) assert(p[k] == i); }
    if (argc > 2) assert(used() < start + 60);   /* they can be used again */
    puts("ok"); return 0; }
