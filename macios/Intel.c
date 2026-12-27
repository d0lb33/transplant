/* iOS library entry for a single translated Intel Mac executable. */
#include "m64.h"
#include <dlfcn.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>

extern const uint8_t intel_image[];
extern const char *const intel_host_names[];
extern uint64_t m64_mobile_hosts[];

const m64_image *m64_image_of(uint64_t addr) {
    const m64_image *image = m64_prog.images[0];
    return addr - image->base < image->size ? image : NULL;
}

// Mobile builds use the ahead-of-time scalar callback pool, without libffi.
extern uint64_t intel_virtual(uint64_t addr);
void m64_call_host(cpu_t *c, void *fn, const char *const *enc, int n, int variadic, int fmt, int kind,
                   const char *const *const *cb) {
    m64_die("unexpected desktop signature in iOS package");
}

static void finish(cpu_t *c) {
    c->eip = LD64(0, c->r[4]);
    c->r[4] += 8;
}

static pthread_key_t tls;
static void local_address(cpu_t *c, uint64_t fn) {
    const m64_image *image = m64_prog.images[0];
    void *data = pthread_getspecific(tls);
    if (!data) {
        data = calloc(1, image->tlv_size);
        if (!data || pthread_setspecific(tls, data)) m64_die("cannot create Intel thread storage");
        if (image->tlv_init_size) memcpy(data, (void *)image->tlv_init, image->tlv_init_size);
    }
    c->r[0] = (uint64_t)data + LD64(0, c->r[7] + 16);
    finish(c);
}

// Marshal only the function argument, leaving guest data pointers unchanged.
static void call_with_callback(cpu_t *c, uint64_t fn, int reg) {
    uint64_t guest = c->r[reg];
    c->r[reg] = m64_callback(guest);
    if (m64_in_image(c->r[reg])) m64_die("out of precompiled callback slots");
    m64_call_generic(c, (void *)fn);
    c->r[reg] = guest;
    finish(c);
}

static void callback0(cpu_t *c, uint64_t fn) { call_with_callback(c, fn, 7); }
static void callback1(cpu_t *c, uint64_t fn) { call_with_callback(c, fn, 6); }
static void callback2(cpu_t *c, uint64_t fn) { call_with_callback(c, fn, 2); }
static void callback3(cpu_t *c, uint64_t fn) { call_with_callback(c, fn, 1); }

static void seekg(cpu_t *c, uint64_t fn) {
    c->r[0] = ((uint64_t (*)(uint64_t, void *))fn)(c->r[7], (void *)(c->r[4]+8));
    finish(c);
}

static void register_functions(cpu_t *c, uint64_t fn) {
    typedef struct { const char *name; uint64_t func; } lua_reg;
    const lua_reg *src = (const lua_reg *)c->r[2];
    size_t count = 0;
    while (src && src[count].name) ++count;
    lua_reg *table = calloc(count + 1, sizeof(*table));
    if (!table) m64_die("cannot allocate Lua registration table");
    for (size_t i = 0; i < count; ++i) {
        table[i] = (lua_reg){src[i].name, m64_callback(src[i].func)};
        if (m64_in_image(table[i].func)) m64_die("too many Lua callbacks");
    }
    ((void (*)(uint64_t, uint64_t, lua_reg *))fn)(c->r[7], c->r[6], table);
    free(table);
    finish(c);
}

static void protected_call(cpu_t *c, uint64_t fn) {
    m64_call_protected(c, (void *)fn);
    finish(c);
}

static uint64_t lua_format, lua_error_format;
static const char *(*lua_pushvf)(void *, const char *, va_list);
static void formatted(cpu_t *c, uint64_t fn);

static void bridge_callback(uint64_t addr, const char *name) {
    if (!strcmp(name, "luaL_register")) m64_raw_add(addr, register_functions);
    else if (!strcmp(name, "lua_pcall")) m64_raw_add(addr, protected_call);
    else if (!strcmp(name, "lua_pushfstring") || !strcmp(name, "luaL_error")) {
        lua_pushvf = dlsym(RTLD_SELF, "lua_pushvfstring");
        if (!lua_pushvf) m64_die("missing Lua formatter");
        if (!strcmp(name, "luaL_error")) lua_error_format = addr;
        else lua_format = addr;
        m64_raw_add(addr, formatted);
    }
    else if (strstr(name, "5seekgENS_4fpos")) m64_raw_add(addr, seekg);
    else if (!strcmp(name, "__cxa_atexit") || !strcmp(name, "_tlv_atexit") || !strcmp(name, "lua_newstate"))
        m64_raw_add(addr, callback0);
    else if (!strcmp(name, "pthread_key_create") || !strcmp(name, "lua_sethook") || !strcmp(name, "lua_atpanic") ||
             !strcmp(name, "lua_pushcclosure") || !strcmp(name, "lua_loadx"))
        m64_raw_add(addr, callback1);
    else if (!strcmp(name, "pthread_create")) m64_raw_add(addr, callback2);
    else if (!strcmp(name, "qsort")) m64_raw_add(addr, callback3);
}

#include "m64format.h"

// Darwin arm64 va_list points at consecutive stack slots. The Intel caller can
// supply an existing register save area, or call the variadic entry directly.
static void formatted(cpu_t *c, uint64_t fn) {
    int buffer = fn == (uint64_t)snprintf || fn == (uint64_t)vsnprintf;
    int input = fn == (uint64_t)sscanf || fn == (uint64_t)vsscanf || fn == (uint64_t)fscanf;
    const char *fmt = (const char *)c->r[buffer ? 2 : 6];
    char kinds[128];
    uint64_t words[128], regs[22] = {c->r[7],c->r[6],c->r[2],c->r[1],c->r[8],c->r[9]};
    for (int i = 0; i < 8; ++i) regs[6 + 2*i] = c->x[i].q[0];
    xva v = {buffer ? 24u : 16u, 48, c->r[4]+8, (uint64_t)regs};
    if (fn == (uint64_t)vsnprintf || fn == (uint64_t)vsscanf)
        memcpy(&v, (void *)c->r[buffer ? 1 : 2], sizeof v);
    int n = fmt_kinds(fmt, input ? 3 : 1, kinds, 128);
    for (int i = 0; i < n; ++i) {
        if (kinds[i] == 'L') { double value = va_ld(&v); memcpy(words+i, &value, 8); }
        else words[i] = kinds[i] == 'd' ? va_dbl(&v) : va_int(&v);
    }
    va_list args = (va_list)words;
    void *dest = (void *)c->r[7];
    if (fn == lua_format || fn == lua_error_format) {
        const char *msg = lua_pushvf(dest, fmt, args);
        if (fn == lua_error_format) ((int (*)(void *, const char *, ...))fn)(dest, "%s", msg);
        c->r[0] = (uint64_t)msg;
    } else if (buffer) c->r[0] = vsnprintf(dest, c->r[6], fmt, args);
    else if (fn == (uint64_t)fscanf) c->r[0] = vfscanf(dest, fmt, args);
    else if (input) c->r[0] = vsscanf(dest, fmt, args);
    else c->r[0] = vfprintf(dest, fmt, args);
    finish(c);
}

static void bind_imports(const m64_image *image) {
    m64_cpu_init();
    m64_jmp_init();
    m64_exc_init();
    m64_jit_init();
    const char *formats[] = {"snprintf","vsnprintf","fprintf","sscanf","vsscanf","fscanf", NULL};
    for (int k = 0; formats[k]; k++) m64_raw_name(formats[k], formatted);
    unsigned missing = 0;
    for (unsigned i = 0; i < image->nbind; ++i) {
        const m64_bind *b = &image->binds[i];
        const char *name = b->sym;
        uint64_t addr = m64_raw_key(name);
        if (!strcmp(name, "select$1050")) name = "select";
        if (!addr) addr = (uint64_t)dlsym((b->flags & M64_CXX) ? RTLD_SELF : RTLD_DEFAULT, name);
        if (!addr && strstr(name, "$INODE64")) {
            char *base = strdup(name);
            *strchr(base, '$') = 0;
            addr = (uint64_t)dlsym(RTLD_DEFAULT, base);
            free(base);
        }
        if (!addr && !(b->flags & M64_WEAK)) {
            ++missing;
            if (m64_trace) fprintf(stderr, "m64: unavailable %s\n", name);
        }
        if (addr) bridge_callback(addr, name);
        if (addr && (b->flags & M64_SRET)) m64_native_add(addr, M64_SIG_SRET);
        ST64(0, b->addr, addr ? addr + b->addend : 0);
    }
    if (missing) fprintf(stderr, "m64: %u unresolved Mac imports (M64_TRACE lists names)\n", missing);
    for (int i = 0; intel_host_names[i]; ++i)
        bridge_callback(m64_mobile_hosts[i], intel_host_names[i]);
    extern const uint64_t intel_callbacks[];
    for (const uint64_t *p = intel_callbacks; *p; p++) {
        uint64_t entry = intel_virtual(LD64(0, *p));
        if (m64_in_image(entry)) m64_die("too many virtual callbacks");
        ST64(0, *p, entry);
    }
    if (image->ntlv) {
        if (pthread_key_create(&tls, free)) m64_die("cannot create Intel thread key");
        uint64_t get = m64_raw_name_only("intel_tlv", local_address);
        for (int i = 0; i < image->ntlv; i++) ST64(0, image->tlv + 24*i, get);
    }
}

int m64_noffi(void *state) { return 0; }

int transplant_main(int argc, char **argv) {
    const m64_image *image = m64_prog.images[0];
    void *want = (void *)image->base;
    void *mapped = mmap(want, image->size, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
    if (mapped != want) {
        if (mapped != MAP_FAILED) munmap(mapped, image->size);
        fprintf(stderr, "m64: Intel data address %p unavailable (received %p)\n", want, mapped);
        return 1;
    }
    memcpy(mapped, intel_image, image->size);
    m64_trace = !!getenv("M64_TRACE");
    bind_imports(image);
    char *empty[] = {NULL};
    uint64_t args[] = {argc, (uint64_t)argv, (uint64_t)empty, (uint64_t)empty};
    for (int i = 0; i < image->ninit; ++i) {
        if (m64_trace) fprintf(stderr, "m64: initializer %d at %llx\n", i, image->inits[i]);
        m64_call(image->inits[i], 4, args, 0, NULL, 0, NULL, NULL, NULL, NULL);
    }
    fprintf(stderr, "m64: Intel Mac entry %llx\n", image->main_fn);
    return (int)m64_call(image->main_fn, 4, args, 0, NULL, 0, NULL, NULL, NULL, NULL);
}
