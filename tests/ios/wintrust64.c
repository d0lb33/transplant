// The Windows 11 x64 comparison uses an unsigned PE, a missing file and an unknown provider.
#include "../../w64/wintrust.c"
#include <assert.h>
#include <sys/mman.h>
uint8_t *w64_teb(void) { static uint8_t teb[8192]; return teb; }
int w64_wide(const uint16_t *s, char *o, int n) {
    while (*s && n-- > 1) *o++ = (char)*s++;
    *o = 0;
    return !*s;
}
int w64_hpath(const char *s, char *o, int n) { return strlcpy(o, s, n) < n; }
int main(void) {
    static const uint32_t id[] = {0x00aac56b, 0x11d0cd44, 0xc000c28c, 0xee95c24f}, other[4];
    uint32_t *error = (uint32_t *)(w64_teb() + 0x68);
    for (int i = 0; i < 2; i++) {
        __typeof__(&w_wintrust_WinVerifyTrust) verify = i ? w_wintrust_WinVerifyTrustEx : w_wintrust_WinVerifyTrust;
        wt_file file = {.size = sizeof file, .path = u"unsigned.exe"};
        wt_data data = {.size = sizeof data, .choice = 1, .ui = 2, .file = &file};
        assert(verify(NULL, id, &data) == 0x800b0100 && *error == 0x800b0100 && !data.state);
        file.path = u"missing.exe";
        assert(verify(NULL, id, &data) == 0x80092003 && *error == 0x80092003);
        assert(verify(NULL, other, &data) == 0x800b0001 && !*error);
        file.path = u"unsigned.exe";
        data.action = 1;
        assert(verify(NULL, id, &data) == 0x800b0100 && data.state);
        data.action = 2;
        assert(!verify(NULL, id, &data) && !data.state);
        assert(verify(NULL, id, &data));  // cannot close twice
        data.action = 0;
        file.path = u"has-directory.exe";
        assert(verify(NULL, id, &data) == 0x800b0001);
        file.path = u"truncated.exe";
        assert(verify(NULL, id, &data));
        data.size = 4;
        assert(verify(NULL, id, &data));
        assert(verify(NULL, NULL, NULL));
    }
}
