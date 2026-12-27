#pragma once
/* ---------------------------------------------------------------- formats */
/* the kinds of a format's further arguments: 'i' integer or pointer, 'd' double, 'L' long double. kind: 1 printf,
   2 NSString (%@ is an object), 3 scanf (every conversion a pointer). A positional conversion (%2$f, a width *3$)
   types the argument it names: read in order, "%2$s %1$f" typed the double as the string's pointer and the reverse.
   An argument no conversion names stays an integer. Returns how many arguments are typed (the highest named). */
static int fmt_kinds(const char *f, int kind, char *out, int max) {
    int n = 0, top = 0;
    if (!f || max <= 0) return 0;
    memset(out, 'i', (size_t)max);
#define FK_PUT(no, k) do { int no_ = (no); if (no_ >= 1 && no_ <= max) { out[no_ - 1] = (k); if (no_ > top) top = no_; } } while (0)
#define FK_POS(var) do { const char *q_ = p; int v_ = 0; while (*q_ >= '0' && *q_ <= '9' && v_ < 100000) v_ = v_ * 10 + (*q_++ - '0'); if (*q_ == '$' && v_ > 0) { var = v_; p = q_ + 1; } } while (0)
    for (const char *p = f; *p; p++) {
        if (*p != '%') continue;
        p++;
        if (*p == '%') continue;
        int argno = 0; FK_POS(argno);
        if (kind == 3) {
            int sup = 0;
            if (*p == '*') { sup = 1; p++; }
            while (*p && strchr("0123456789hlLqjzt", *p)) p++;
            if (*p == '[') { p++; if (*p == '^') p++; if (*p == ']') p++; while (*p && *p != ']') p++; }
            if (!*p) break;
            if (!sup) FK_PUT(argno ? argno : ++n, 'i');
            continue;
        }
        while (*p && strchr("-+ #0'", *p)) p++;
        if (*p == '*') { p++; int w = 0; FK_POS(w); FK_PUT(w ? w : ++n, 'i'); } else while (*p >= '0' && *p <= '9') p++;
        if (*p == '.') { p++; if (*p == '*') { p++; int w = 0; FK_POS(w); FK_PUT(w ? w : ++n, 'i'); } else while (*p >= '0' && *p <= '9') p++; }
        int L = 0;
        while (*p && strchr("hlLqjztI", *p)) { if (*p == 'L') L = 1; p++; }
        if (!*p) break;
        char k = 0;
        switch (*p) {
        case 'e': case 'E': case 'f': case 'F': case 'g': case 'G': case 'a': case 'A': k = L ? 'L' : 'd'; break;
        case '@': case 'd': case 'i': case 'o': case 'u': case 'x': case 'X': case 'c': case 'C': case 's': case 'S':
        case 'p': case 'n': case 'D': case 'U': case 'O': k = 'i'; break;
        default: break;
        }
        if (k) FK_PUT(argno ? argno : ++n, k);
    }
#undef FK_PUT
#undef FK_POS
    return top;
}
/* the program's x86-64 va_list: gp_offset, fp_offset (into the register save area), overflow area, save area */
typedef struct { uint32_t gp, fp; uint64_t ov, save; } xva;
static uint64_t va_int(xva *v) { if (v->gp < 48) { uint64_t w = LD64(0, v->save + v->gp); v->gp += 8; return w; } uint64_t w = LD64(0, v->ov); v->ov += 8; return w; }
static uint64_t va_dbl(xva *v) { if (v->fp < 176) { uint64_t w = LD64(0, v->save + v->fp); v->fp += 16; return w; } uint64_t w = LD64(0, v->ov); v->ov += 8; return w; }
static double va_ld(xva *v) { v->ov = (v->ov + 15) & ~15ull; double d = f80_load((const uint8_t *)(uintptr_t)v->ov); v->ov += 16; return d; }
