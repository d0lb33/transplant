/* Windows domain names. Keep the ICU dependency on this object, including for
   previously generated projects and the stand-alone 64-bit Mac runtime. */
#include "w64.h"
#include <string.h>
#include <unicode/uidna.h>
__asm__(".linker_option \"-licucore\"");

enum { ALLOW_UNASSIGNED = 1, STD3 = 2, INVALID_PARAMETER = 87, INSUFFICIENT_BUFFER = 122,
       INVALID_NAME = 123, INVALID_FLAGS = 1004, NO_UNICODE_TRANSLATION = 1113 };

static int fail(uint32_t code) {
    *(uint32_t *)(w64_teb() + 0x68) = code;
    return 0;
}

/* The DNS wire limit of 255 includes length bytes and the root. The longest
   presentation is 253 characters, an optional final dot, and an optional NUL. */
static int valid_ascii(const uint16_t *s, int n, int strict) {
    if (!n || n > 254 || (n == 254 && s[n - 1] != '.')) return 0;
    int label = 0;
    for (int i = 0; i < n; ++i) {
        unsigned c = s[i];
        if (c == '.') {
            if (!label || (strict && s[i - 1] == '-')) return 0;
            label = 0;
            continue;
        }
        if (c <= 32 || c >= 127 || ++label > 63) return 0;
        if (strict && !(c >= 'a' && c <= 'z') && !(c >= 'A' && c <= 'Z') &&
            !(c >= '0' && c <= '9') && !(c == '-' && label > 1)) return 0;
    }
    return !strict || s[n - 1] != '-';
}

W64(normaliz, IdnToAscii, int, uint32_t flags, const uint16_t *src, int count, uint16_t *out, int capacity) {
    if (flags & ~(ALLOW_UNASSIGNED | STD3)) return fail(INVALID_FLAGS);
    if (!src || count < -1 || !count || capacity < 0) return fail(INVALID_PARAMETER);
    if (!out && capacity) return fail(INSUFFICIENT_BUFFER);

    int nul = count == -1;
    if (nul) {
        count = 0;
        while (src[count]) ++count;
    } else if (!src[count - 1]) {
        --count;
        nul = 1;
    }
    int ascii = 1;
    for (int i = 0; i < count; ++i) {
        unsigned c = src[i];
        if (c <= 32 || c == 127) return fail(INVALID_NAME);
        if (c > 127) ascii = 0;
        if (c >= 0xd800 && c <= 0xdfff) {
            if (c >= 0xdc00 || ++i == count || src[i] < 0xdc00 || src[i] > 0xdfff)
                return fail(NO_UNICODE_TRANSLATION);
        }
    }

    /* Preserve the spelling of ASCII names. Use a private buffer for Unicode:
       ICU can produce partial output on error and adds a NUL when it has room. */
    UChar converted[255];
    const uint16_t *result = src;
    int n = count;
    if (!ascii) {
        UErrorCode status = U_ZERO_ERROR;
        UIDNAInfo info = UIDNA_INFO_INITIALIZER;
        uint32_t options = UIDNA_NONTRANSITIONAL_TO_ASCII | UIDNA_CHECK_BIDI | UIDNA_CHECK_CONTEXTJ;
        if (flags & STD3) options |= UIDNA_USE_STD3_RULES;
        UIDNA *idna = uidna_openUTS46(options, &status);
        if (U_FAILURE(status)) return fail(status == U_MEMORY_ALLOCATION_ERROR ? 8 : INVALID_NAME);
        n = uidna_nameToASCII(idna, src, count, converted, 255, &info, &status);
        uidna_close(idna);
        /* Windows applies the ASCII hyphen rules only under STD3. UTS #46
           rejects these even in its permissive mode. Check them below. */
        uint32_t errors = info.errors & ~(UIDNA_ERROR_LEADING_HYPHEN | UIDNA_ERROR_TRAILING_HYPHEN | UIDNA_ERROR_HYPHEN_3_4);
        if (U_SUCCESS(status) && errors == UIDNA_ERROR_DISALLOWED && (flags & ALLOW_UNASSIGNED)) {
            /* Only the older ICU API supports the Windows unassigned option. */
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
            status = U_ZERO_ERROR;
            n = uidna_IDNToASCII(src, count, converted, 255, flags, NULL, &status);
#pragma clang diagnostic pop
            errors = 0;
        }
        if (U_FAILURE(status) || errors) return fail(status == U_MEMORY_ALLOCATION_ERROR ? 8 : INVALID_NAME);
        result = converted;
    }
    if (!valid_ascii(result, n, flags & STD3)) return fail(INVALID_NAME);
    if (capacity) {
        if (capacity < n + nul) return fail(INSUFFICIENT_BUFFER);
        memmove(out, result, n * sizeof *out);
        if (nul) out[n] = 0;
    }
    return n + nul;
}
