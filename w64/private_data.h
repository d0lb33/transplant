/* What a program hangs on a Direct3D or DXGI object under a GUID of its own (SetPrivateData), for the object's life.
   Halo: Reach keeps the staging copy of a texture this way, and reads it back when it unmaps it. An object given with
   SetPrivateDataInterface is held until it is replaced or the owner goes, and each read of it counts one more reference. */
#pragma once
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
struct kept_data { struct kept_data *next; uint8_t guid[16]; uint32_t size; int counted; uint8_t bytes[]; };
static pthread_mutex_t kept_lock = PTHREAD_MUTEX_INITIALIZER;
static void *kept_object(const struct kept_data *k) { void *o; memcpy(&o, k->bytes, sizeof o); return o; }
/* the program's own methods run here, so never inside the lock */
static void kept_count(void *o, int slot) { ((WINAPI64 uint32_t (*)(void *))A64_FN((*(void ***)o)[slot]))(o); }
static void kept_free(struct kept_data *k) { while (k) { struct kept_data *n = k->next; if (k->counted) kept_count(kept_object(k), 2); free(k); k = n; } }
static uint32_t kept_set(struct kept_data **at, const void *guid, uint32_t size, const void *data, int counted) {
    if (!guid) return 0x80070057u;
    struct kept_data *add = 0, *old = 0;
    if (data) { if (!(add = malloc(sizeof *add + size))) return 0x8007000eu; add->size = size; add->counted = counted; memcpy(add->guid, guid, 16); memcpy(add->bytes, data, size); if (counted) kept_count(kept_object(add), 1); }
    pthread_mutex_lock(&kept_lock);
    for (struct kept_data **p = at; *p; p = &(*p)->next) if (!memcmp((*p)->guid, guid, 16)) { old = *p; *p = old->next; old->next = 0; break; }
    if (add) { add->next = *at; *at = add; }
    pthread_mutex_unlock(&kept_lock);
    uint32_t r = add || old ? 0 : 1; kept_free(old); return r; }     /* S_FALSE: there was nothing to take away */
static uint32_t kept_get(struct kept_data **at, const void *guid, uint32_t *size, void *data) {
    if (!guid || !size) return 0x80070057u;
    uint32_t room = *size, r = 0x887a0002u; void *o = 0; *size = 0;  /* DXGI_ERROR_NOT_FOUND */
    pthread_mutex_lock(&kept_lock);
    for (struct kept_data *k = *at; k; k = k->next) if (!memcmp(k->guid, guid, 16)) { *size = k->size; r = 0;
        if (data) { if (room < k->size) r = 0x887a0003u; else { memcpy(data, k->bytes, k->size); if (k->counted) o = kept_object(k); } } break; }     /* DXGI_ERROR_MORE_DATA */
    pthread_mutex_unlock(&kept_lock);
    if (o) kept_count(o, 1);
    return r; }
#define PRIVATE_DATA(T, get, set, set_object) \
    static WINAPI64 uint32_t get(T *o, const void *g, uint32_t *n, void *d) { return kept_get(&o->data, g, n, d); } \
    static WINAPI64 uint32_t set(T *o, const void *g, uint32_t n, const void *d) { return kept_set(&o->data, g, n, d, 0); } \
    static WINAPI64 uint32_t set_object(T *o, const void *g, void *i) { return kept_set(&o->data, g, sizeof i, i ? &i : 0, 1); }
