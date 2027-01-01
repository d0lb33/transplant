/* A Direct3D 12 shader (DXIL, or the older DXBC) as Metal source, made on the device. w64/dxil_metal.cpp, with dxil-spirv and SPIRV-Cross (tools/dxil_kit.py). */
#pragma once
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
#define DXIL_METAL_VERSION 2     /* goes up when the source for the same shader changes: kept results are then made again */
typedef struct { char *source, *note, *why; } dxil_metal_result;     /* note: what Apple's converter would say (JSON). why: the reason there is no source */
/* kind: "vs", "ps", "pd" (a pixel shader with two sources to blend) or "cs". 1: there is source. Safe on any thread and for damaged input. Free the result in both cases */
int dxil_metal(const char *kind, const void *code, size_t n, dxil_metal_result *r);
void dxil_metal_free(dxil_metal_result *r);
#ifdef __cplusplus
}
#endif
