/* A number too large for a texture's format becomes the largest one it has, as in Direct3D. iOS stores infinity instead, and what
   is later worked out from that can be not a number: black shapes. The shaders of a build ask Xcode's compiler for it
   (tools/build_dx11lib.py). No option of the device's own compiler is known to do it, so a shader that is made there (Direct3D 9 and 11) does it
   itself, but only where the target is that small: a function constant says so when the pipeline is made, and a texture of
   32-bit numbers keeps them. Off on a Mac, which stores them right. The code that includes this counts references itself. */
#pragma once
#ifndef SMALL_FORMATS
#include <TargetConditionals.h>
#define SMALL_FORMATS (TARGET_OS_IOS && !TARGET_OS_MACCATALYST)
#endif
#import <Metal/Metal.h>
#if SMALL_FORMATS
#import <objc/runtime.h>
#include <ctype.h>
#include <string.h>
#define SMALL_AT 60
static uint32_t small_kind(MTLPixelFormat f) {
    return f == MTLPixelFormatRGBA16Float || f == MTLPixelFormatRG16Float || f == MTLPixelFormatR16Float ? 1 : f == MTLPixelFormatRG11B10Float ? 2 : f == MTLPixelFormatRGB9E5Float ? 3 : 0;
}
/* Puts small_cap around what the source gives a color target (ret.c0 = …; or out.c0 = …;) or a storage texture (u0.write(…, place);),
   where that is a float4. The source comes back as it is when there is none. */
static NSString *small_source(NSString *src) {
    static const char head[] = "using namespace metal;\n";
    const char *s = src.UTF8String, *start = s ? strstr(s, head) : 0;
    if (!start) return src;
    start += sizeof head - 1;
    NSMutableData *out = [NSMutableData dataWithBytes:s length:start - s];
    static const char cap[] = "constant uint small_set [[function_constant(60)]];\n"
        "static float4 small_cap(float4 v, uint i) { uint k = small_set >> (2 * i) & 3; float4 m = k == 2 ? float4(65024, 65024, 64512, 65504) : float4(k == 3 ? 65408 : 65504);\n"
        "    return k ? select(v, clamp(v, -m, m), fabs(v) < float4(INFINITY)) : v; }\n";
    [out appendBytes:cap length:sizeof cap - 1];
    int n = 0;
    for (const char *p = start; *p;) {
        const char *value = 0; char own[64]; int slot = 0, used = 0;
        int begins = p == start || !(isalnum((unsigned char)p[-1]) || p[-1] == '_' || p[-1] == '.');
        if (begins && (!strncmp(p, "ret.c", 5) || !strncmp(p, "out.c", 5)) && isdigit((unsigned char)p[5]) && !strncmp(p + 6, " = ", 3)) {
            slot = p[5] - '0'; used = 9;
            snprintf(own, sizeof own, "float4 c%d [[color(%d)]]", slot, slot);
            if (strstr(s, own)) value = p + used;
        } else if (begins && *p == 'u' && isdigit((unsigned char)p[1]) && !strncmp(p + 2, ".write(", 7)) {
            slot = p[1] - '0'; used = 9;
            char at[24]; snprintf(at, sizeof at, "> u%d [[texture(", slot);
            const char *decl = strstr(s, at), *t = decl;
            while (t && t > s && *t != '<') t--;
            if (t && !strncmp(t, "<float,", 7)) value = p + used;
        }
        const char *end = value; int deep = 0;
        for (; end && *end; end++) {
            if (strchr("([{", *end)) deep++;
            else if (strchr(")]}", *end)) deep--;
            else if (!deep && (*end == ',' || *end == ';')) break;
        }
        if (!end || !*end || slot > 7) { [out appendBytes:p++ length:1]; continue; }
        char tail[16]; snprintf(tail, sizeof tail, ", %du)", slot);
        [out appendBytes:p length:value - p]; [out appendBytes:"small_cap(" length:10]; [out appendBytes:value length:end - value]; [out appendBytes:tail length:strlen(tail)];
        p = end; n++;
    }
    return n ? [[[NSString alloc] initWithData:out encoding:NSUTF8StringEncoding] autorelease] : src;
}
static char g_small_library, g_small_made;
static id<MTLFunction> small_made(id<MTLLibrary> l, NSString *name, uint32_t set) {
    MTLFunctionConstantValues *v = [[MTLFunctionConstantValues new] autorelease]; [v setConstantValue:&set type:MTLDataTypeUInt atIndex:SMALL_AT];
    NSError *e = nil; id<MTLFunction> f = [l newFunctionWithName:name constantValues:v error:&e];
    if (!f) fprintf(stderr, "d3d: %s for a small format: %s\n", name.UTF8String, e.localizedDescription.UTF8String ?: "no such function");
    return f;
}
/* The function of a library that small_source was used for, with nothing small. The caller owns it. */
static id<MTLFunction> small_first(id<MTLLibrary> l, NSString *name) {
    id<MTLFunction> f = [l newFunctionWithName:name];
    if (!f || !f.functionConstantsDictionary[@"small_set"]) return f;
    [f release]; f = small_made(l, name, 0);
    if (f) objc_setAssociatedObject(f, &g_small_library, l, OBJC_ASSOCIATION_RETAIN);
    return f;
}
/* The same function for these targets: two bits for each, from small_kind. Itself where nothing is small, or if it came with the app. */
static id<MTLFunction> small_for(id<MTLFunction> f, uint32_t set) {
    id<MTLLibrary> l = f && set ? objc_getAssociatedObject(f, &g_small_library) : nil;
    if (!l) return f;
    @synchronized (f) {
        NSMutableDictionary *made = objc_getAssociatedObject(f, &g_small_made);
        if (!made) { made = [NSMutableDictionary dictionary]; objc_setAssociatedObject(f, &g_small_made, made, OBJC_ASSOCIATION_RETAIN); }
        id<MTLFunction> g = made[@(set)];
        if (!g) { g = [small_made(l, f.name, set) autorelease]; if (!g) return f; made[@(set)] = g; }
        return g;
    }
}
/* The compute pipeline for what is bound: the one given where nothing is small. Kept with the function. */
static id<MTLComputePipelineState> small_compute(id<MTLComputePipelineState> plain, id<MTLFunction> f, uint32_t set) {
    id<MTLFunction> g = small_for(f, set);
    if (g == f) return plain;
    @synchronized (g) {
        id<MTLComputePipelineState> p = objc_getAssociatedObject(g, &g_small_made);
        if (!p) { NSError *e = nil; p = [[g.device newComputePipelineStateWithFunction:g error:&e] autorelease]; if (!p) return plain; objc_setAssociatedObject(g, &g_small_made, p, OBJC_ASSOCIATION_RETAIN); }
        return p;
    }
}
#else
#define small_kind(f) 0u
#define small_source(s) (s)
#define small_first(l, name) [(l) newFunctionWithName:(name)]
#define small_for(f, set) (f)
#endif
