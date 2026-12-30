#pragma once
#include <stdint.h>
#include <stdlib.h>

/* Immutable, generated alongside app_mods. Old builds have no provider table. */
typedef struct {
    const char *const *paths;    /* game-relative, same order as app_mods */
    const char *const *absent;   /* names which must never reach a native provider */
    const unsigned char *proxy; /* only these modules can forward to a native DLL of the same name */
} w64_providers;
extern const w64_providers daisy_providers64;
int w64_has_providers(void);
void w64_use_providers(const w64_providers *plan);
void *w64_module_handle(const char *name);
uint32_t w64_process_modules(uint64_t *out, uint32_t slots, uint32_t *host);
void w64_log_attach_event(const char *event);
uint32_t *w64_attach_error(void);
#if W64_LIFTED
void w64_attach_thunk(const a64_thunk *t, cpu_t *c);
/* Some single-file runtime tests link without the loader. */
extern void *w64_system_region(uint64_t address, uint64_t *info) __attribute__((weak_import));
extern void *w64_guest_export(void *module, const char *name, void *fn) __attribute__((weak_import));
extern void w64_image_modes(const w64_mod *image) __attribute__((weak_import));
#endif
void w64_attach_call(const char *name, uint64_t result, uint32_t before, uint32_t after,
                     uint32_t second, uint32_t third, uint32_t fourth);
static inline int w64_log_modules(void) {
    const char *s = getenv("W64_MODULE_LOG");
    return s && (*s == '1' || *s == '2');
}
static inline int w64_wintrust_log(void) {
    const char *s = getenv("W64_WINTRUST_LOG");
    return s && s[0] == '1' && !s[1];
}
