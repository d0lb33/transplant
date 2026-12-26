#pragma once

/* Immutable, generated alongside app_mods. Old builds have no provider table. */
typedef struct {
    const char *const *paths;    /* game-relative, same order as app_mods */
    const char *const *absent;   /* names which must never reach a native provider */
    const unsigned char *proxy; /* only these modules can forward to a native DLL of the same name */
} w64_providers;
extern const w64_providers daisy_providers64;
int w64_has_providers(void);
void w64_use_providers(const w64_providers *plan);
