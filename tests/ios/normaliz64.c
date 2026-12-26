#include <assert.h>
#include "../../w64/normaliz.c"

static uint32_t teb[32];
uint8_t *w64_teb(void) { return (uint8_t *)teb; }
#define LAST teb[0x68 / 4]
#define convert w_normaliz_IdnToAscii
#define ERROR(code, ...) do { LAST = 0; assert(!convert(__VA_ARGS__)); assert(LAST == (code)); } while (0)

static void name(unsigned flags, const uint16_t *input, const char *ascii) {
    int len = 0, size = (int)strlen(ascii);
    while (input[len]) ++len;
    for (int mode = -1; mode <= 1; ++mode) {
        int count = mode < 0 ? -1 : len + mode, want = size + (mode != 0);
        uint16_t out[260];
        memset(out, 0xff, sizeof out);
        LAST = 42;
        assert(convert(flags, input, count, NULL, 0) == want && LAST == 42);
        assert(convert(flags, input, count, out, 0) == want && out[0] == 0xffff);
        if (want > 1) {
            ERROR(122, flags, input, count, out, want - 1);
            assert(out[0] == 0xffff);
        }
        assert(convert(flags, input, count, out, want) == want);
        for (int i = 0; i < want; ++i) assert(out[i] == (uint8_t)ascii[i]);
        assert(out[want] == 0xffff);
    }
}

int main(void) {
    assert(!strcmp(r_normaliz_IdnToAscii.dll, "normaliz.dll"));
    assert(!strcmp(r_normaliz_IdnToAscii.name, "IdnToAscii"));
    name(0, u"Example.COM.", "Example.COM.");
    name(2, u"b\u00fccher.example", "xn--bcher-kva.example");
    name(0, u"bu\u0308cher\u3002example", "xn--bcher-kva.example");
    name(0, u"\u4f8b\u3048.\u30c6\u30b9\u30c8", "xn--r8jz45g.xn--zckzah");
    name(0, u"fa\u00df.de", "xn--fa-hia.de");
    name(0, u"_game.-srv", "_game.-srv");
    name(1, u"\u0378", "xn--zva");
    ERROR(123, 0, u"\u0378", -1, NULL, 0);
    ERROR(123, 2, u"_game.example", -1, NULL, 0);
    ERROR(123, 2, u"abc-.test", -1, NULL, 0);
    ERROR(123, 2, u"-example", -1, NULL, 0);
    ERROR(123, 0, u"", -1, NULL, 0);
    ERROR(123, 0, u".test", -1, NULL, 0);
    ERROR(123, 0, u"example..test", -1, NULL, 0);
    ERROR(123, 0, u"bad name", -1, NULL, 0);
    ERROR(123, 0, u"a\0b", 3, NULL, 0);
    ERROR(1113, 0, ((uint16_t[]){0xd800, 'a'}), 2, NULL, 0);
    ERROR(1113, 0, ((uint16_t[]){0xdc00}), 1, NULL, 0);
    ERROR(87, 0, NULL, -1, NULL, 0);
    ERROR(87, 0, u"a", -2, NULL, 0);
    ERROR(87, 0, u"a", 0, NULL, 0);
    ERROR(87, 0, u"a", -1, NULL, -1);
    ERROR(122, 0, u"a", 1, NULL, 1);
    ERROR(1004, 0x1000, u"a", -1, NULL, 0);
    uint16_t longname[256];
    for (int i = 0; i < 256; ++i) longname[i] = 'a';
    assert(convert(0, longname, 63, NULL, 0) == 63);
    ERROR(123, 0, longname, 64, NULL, 0);
    longname[63] = longname[127] = longname[191] = '.';
    assert(convert(0, longname, 253, NULL, 0) == 253);
    ERROR(123, 0, longname, 254, NULL, 0);
    longname[253] = '.';
    assert(convert(0, longname, 254, NULL, 0) == 254);
    return 0;
}
