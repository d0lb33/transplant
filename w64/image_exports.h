/* The PE view of a system library in an ARM64 build. The guest can list
   names and call the same registered Windows functions by their RVAs.
   Dispatch consults only our immutable table, never a pointer from the
   guest-visible copy. There are no executable mappings or generated code. */
#pragma once

typedef struct {
    const char *name;
    uint8_t *img;
    uint32_t size, count, entries;
    const w64_native **functions;
} system_image;
static system_image native_images[256];
#if W64_LIFTED
static _Atomic unsigned published_images;
extern int a64_registered(uint64_t) __attribute__((weak_import));

static int image_order(const void *a, const void *b) {
    const w64_native *x = *(const w64_native *const *)a, *y = *(const w64_native *const *)b;
    int order = strcmp(x->name, y->name);
    return order ? order : (x > y) - (x < y);   /* first registration wins */
}
static void image_names(system_image *im) {
    if (!a64_registered) return;   /* standalone loader fixtures */
    unsigned long size = 0;
    const w64_native *r = (void *)getsectiondata((void *)&_mh_execute_header, "__DATA", "w64nat", &size);
    if (!r) return;
    const char *name = im->name;
    int winsock = !strcasecmp(name, "ws2_32.dll");
    size_t n = 0, cap = 0;
    const w64_native **v = NULL;
    for (unsigned long i = 0; i < size / sizeof *r; i++) {
        if (strcasecmp(r[i].dll, name) && !(winsock && !strcasecmp(r[i].dll, "wsock32.dll"))) continue;
        if (r[i].name[0] == '#' || !a64_registered((uintptr_t)r[i].fn)) continue;
        extern int w64_plugin_mode;
        if (!w64_plugin_mode && !strcmp(r[i].name, "wine_get_version")) continue;
        if (!strcasecmp(name, "kernel32.dll") && (!strcmp(r[i].name, "WaitOnAddress") ||
             !strcmp(r[i].name, "WakeByAddressAll") || !strcmp(r[i].name, "WakeByAddressSingle"))) continue;
        if (n == cap) {
            cap = cap ? 2 * cap : 16;
            const w64_native **more = realloc(v, cap * sizeof *v);
            if (!more) { free(v); return; }
            v = more;
        }
        v[n++] = &r[i];
    }
    if (!n) return;
    qsort(v, n, sizeof *v, image_order);
    size_t count = 0, bytes = 40 + strlen(im->name) + 1;
    for (size_t i = 0; i < n; i++) {
        if (count && !strcmp(v[i]->name, v[count-1]->name)) {
            if (winsock && !strcasecmp(v[i]->dll, name)) v[count-1] = v[i];
            continue;
        }
        v[count++] = v[i];
        bytes += 10 + strlen(v[i]->name) + 1;  /* RVA, name RVA, ordinal, name */
    }
    if (count > UINT16_MAX || bytes > (1u << 24)) { free(v); return; }
    im->functions = v;
    im->count = (uint32_t)count;
    im->entries = (uint32_t)((4096 + bytes + 4095) & ~4095ull);
    im->size = (im->entries + 8 * im->count + 4095) & ~4095u;
}
static void image_section(uint8_t *s, const char *name, uint32_t start, uint32_t size) {
    memcpy(s, name, strlen(name));
    uint32_t *fields = (uint32_t *)(s + 8);
    fields[0] = size;
    fields[1] = start;
    fields[2] = size;
    fields[3] = start;
    fields[7] = 0x40000040;  /* initialized data, read */
}
static void image_directory(const system_image *im) {
    if (!im->count) return;
    uint8_t *m = im->img, *nt = m + 0x40, *oh = nt + 24;
    *(uint16_t *)(nt + 6) = 2;
    *(uint32_t *)(oh + 4) = im->size - im->entries;
    *(uint32_t *)(oh + 8) = im->entries - 4096;
    *(uint32_t *)(oh + 20) = im->entries;
    *(uint32_t *)(oh + 112) = 4096;
    *(uint32_t *)(oh + 116) = im->entries - 4096;
    image_section(oh + 240, ".edata", 4096, im->entries - 4096);
    image_section(oh + 280, ".daisy", im->entries, im->size - im->entries);
    /* These are guest code addresses. Only the ARM64 dispatcher can call
       them. The underlying host mapping has no execute permission. */
    *(uint32_t *)(oh + 280 + 36) = 0x60000020;
    uint32_t *dir = (uint32_t *)(m + 4096);
    uint32_t *rvas = dir + 10, *names = rvas + im->count;
    uint16_t *ordinals = (uint16_t *)(names + im->count);
    char *text = (char *)(ordinals + im->count);
    dir[3] = (uint32_t)((uint8_t *)text - m);
    dir[4] = 1;
    dir[5] = dir[6] = im->count;
    dir[7] = (uint32_t)((uint8_t *)rvas - m);
    dir[8] = (uint32_t)((uint8_t *)names - m);
    dir[9] = (uint32_t)((uint8_t *)ordinals - m);
    strcpy(text, im->name);
    text += strlen(text) + 1;
    for (uint32_t i = 0; i < im->count; i++) {
        rvas[i] = im->entries + 8 * i;
        ordinals[i] = (uint16_t)i;
        names[i] = (uint32_t)((uint8_t *)text - m);
        strcpy(text, im->functions[i]->name);
        text += strlen(text) + 1;
    }
}

static const system_image *system_at(uint64_t address) {
    unsigned n = atomic_load_explicit(&published_images, memory_order_acquire);
    for (unsigned i = 0; i < n; i++) {
        const system_image *im = &native_images[i];
        if (address - (uintptr_t)im->img < im->size) return im;
    }
    return NULL;
}

/* VirtualQuery and GetModuleHandleEx(FROM_ADDRESS) share the loader's
   boundaries, even before anyone has read the module's headers. */
void *w64_system_region(uint64_t address, uint64_t *info) {
    const system_image *im = system_at(address);
    if (!im) return NULL;
    if (info) {
        uint64_t page = address & ~4095ull, base = (uintptr_t)im->img;
        int code = im->count && page >= base + im->entries;
        uint64_t end = base + (code || !im->count ? im->size : im->entries);
        info[0] = page;
        info[1] = base;
        info[2] = 0x80;  /* image allocation, PAGE_EXECUTE_WRITECOPY */
        info[3] = end - page;
        info[4] = 0x1000 | ((uint64_t)(code ? 0x20 : 2) << 32);
        info[5] = 0x1000000;  /* MEM_IMAGE */
    }
    return im->img;
}

/* Keep native runtime-to-runtime calls on the host ABI. Only return a
   guest entry if the selected provider resolved exactly this function. */
void *w64_guest_export(void *module, const char *name, void *fn) {
    const system_image *im = system_at((uintptr_t)module);
    if (!im || im->img != module || (uintptr_t)name < 65536) return fn;
    unsigned lo = 0, hi = im->count;
    while (lo < hi) {
        unsigned mid = lo + (hi - lo) / 2;
        int order = strcmp(im->functions[mid]->name, name);
        if (!order) return im->functions[mid]->fn == fn ? im->img + im->entries + 8 * mid : fn;
        if (order < 0) lo = mid + 1;
        else hi = mid;
    }
    return fn;
}

/* Called on a dispatch miss or for a native callback. Safe on the fault
   path: no lock, no allocation, no access to the image's guest pages. */
uint64_t w64_image_function(uint64_t a) {
    const system_image *im = system_at(a);
    if (!im) return 0;
    uint64_t delta = a - (uintptr_t)im->img - im->entries;
    if (!(delta & 7) && delta / 8 < im->count)
        return (uintptr_t)im->functions[delta / 8]->fn;
    return 0;
}
#endif
