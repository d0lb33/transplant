/* The mouse and the keyboard as raw input names them. A program that finds no mouse in the list may hide its cursor or wait
   for one. The handles are the ones that GetRawInputData gives with a movement or a key. Each function returns what Windows'
   own does, and leaves its error in *err. */
#pragma once
#include <stdint.h>
#include <string.h>

enum { RAW_MOUSE = 1, RAW_KEYS = 2 };

/* RAWINPUTDEVICELIST of a 64-bit program: a handle, then the type (0 a mouse, 1 a keyboard) */
static uint32_t raw_devices(uint8_t *list, uint32_t *n, uint32_t size, int here, uint32_t *err) {
    if (!n || size != 16) { *err = 87; return ~0u; }
    uint32_t all = here ? 2 : 0, room = *n;
    if (!list) { *n = all; return 0; }
    if (room < all) { *n = all; *err = 122; return ~0u; }
    for (uint32_t i = 0; i < all; i++) {
        uint64_t handle = i ? RAW_KEYS : RAW_MOUSE; uint32_t type[2] = {i, 0};
        memcpy(list + 16 * i, &handle, 8); memcpy(list + 16 * i + 8, type, 8);
    }
    return all;
}

/* The name counts characters with its closing zero, the other two count bytes. */
static uint32_t raw_device(uint64_t handle, uint32_t what, void *out, uint32_t *n, int wide, uint32_t *err) {
    static const char *const names[] = {
        "\\\\?\\HID#VID_05AC&PID_0001&MI_01#1&0&0&0000#{378de44c-56ef-11d1-bc8c-00a0c91405dd}",
        "\\\\?\\HID#VID_05AC&PID_0001&MI_00#1&0&0&0000#{884b96c3-56ef-11d1-bc8c-00a0c91405dd}"};
    if (!n) { *err = 87; return ~0u; }
    if (handle != RAW_MOUSE && handle != RAW_KEYS) { *err = 6; return ~0u; }
    int keys = handle == RAW_KEYS; const char *name = names[keys];
    uint32_t need;
    if (what == 0x20000007) need = (uint32_t)strlen(name) + 1;       /* RIDI_DEVICENAME */
    else if (what == 0x2000000b) need = 32;                          /* RIDI_DEVICEINFO */
    else if (what == 0x20000005) need = 0;                           /* RIDI_PREPARSEDDATA: only other devices have it */
    else { *err = 87; return ~0u; }
    if (!out) { *n = need; return 0; }
    if (*n < need) { *n = need; *err = 122; return ~0u; }
    if (what == 0x20000007) for (uint32_t i = 0; i < need; i++) { if (wide) ((uint16_t *)out)[i] = (uint8_t)name[i]; else ((char *)out)[i] = name[i]; }
    else if (need) {
        uint32_t mouse[8] = {32, 0, 2, 5, 0, 1}, board[8] = {32, 1, 4, 0, 1, 12, 3, 101};
        memcpy(out, keys ? board : mouse, 32);
    }
    return need;
}
