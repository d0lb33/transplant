/* rows64 <library>: the fault tables of a loaded library go from the addresses, and every row is still found (w64/fault_rows.h). */
#define GUEST64 1
#define DAISY_EXTERNAL_W64_IMAGES 1
#include "../../w64/a64glue.c"
#undef NDEBUG
#include <assert.h>
const w64_mod *w64_main;   // of the loader
uint32_t w64_tlsgen[1088]; const void *daisy64_code[2]; void (*daisy64_drop_lock)(const void *cpu);
static a64_reg reg[1]; const a64_reg (*daisy64_a64_at)[] = (void *)reg;
static int mapped(uint64_t at) { vm_address_t a = at; vm_size_t n; vm_region_basic_info_data_64_t i; mach_msg_type_number_t c = VM_REGION_BASIC_INFO_COUNT_64; mach_port_t o;
    return !vm_region_64(mach_task_self(), &a, &n, VM_REGION_BASIC_INFO_64, (vm_region_info_t)&i, &c, &o) && a <= at; }
int main(int argc, char **argv) {
    a64_row late[5]; void *l = dlopen(argv[1], RTLD_NOW); assert(l); const a64_row *row = dlsym(l, "rows"), *end = dlsym(l, "rows_end"); uint64_t code = (uint64_t)dlsym(l, "code"); int n = (int)(end - row); uint32_t at = 0; assert(n == 600000);
    int own = 0; assert(!rows_away(&own) && !rows_away(0));           /* not of a library with such tables */
    assert(rows_find(row, end, code + 4, &at, late) && at == 1 && !late[0].pc);            /* before, from memory */
    uint64_t away = rows_away(row); assert(away > 4 << 20 && away <= n * 8ull && !mapped(g_rowlo) && !mapped(g_rowhi - 0x4000) && mapped(code));
    assert(!rows_away(row));                                          /* once */
    for (int k = 0; k < n; k += k < 5000 || k > n - 5000 ? 1 : 997) { int m = k % 1000, yes = rows_find(row + (k / 1000 * 1000), end, code + 4ull * k, &at, late);
        if (m == 7 || m == 8) { assert(!yes); continue; }             /* a row that belongs to the one before it (pinned.h a64_late) */
        assert(yes && at == (uint32_t)k); if (m == 6) assert(late[0].at == k + 1u && late[1].at == k + 2u && !late[2].pc); else assert(!late[0].pc); }
    /* and where those are on both sides of what is gone */
    for (uint64_t edge = g_rowlo; edge; edge = edge == g_rowlo ? g_rowhi : 0) for (const a64_row *w = (const a64_row *)edge - 1100; w < (const a64_row *)edge + 1100; w++) { int k = (int)(w - row); if (k < 0 || k >= n - 2 || k % 1000 != 6) continue;
        assert(rows_find(w, end, code + 4ull * k, &at, late) && at == (uint32_t)k && late[1].at == k + 2u && !late[2].pc && rows_find(w, w + 2, code + 4ull * k, &at, late) && late[0].pc && !late[1].pc); }
    assert(!rows_find(row, end, code + 2, &at, late) && !rows_find(row, row, code, &at, late) && !rows_find(row + 10, row + 20, code, &at, late) && rows_find(row + 10, row + 20, code + 76, &at, late) && at == 19);
    puts("passed"); return 0; }
