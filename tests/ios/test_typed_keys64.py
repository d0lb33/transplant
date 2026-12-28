"""Which character a key gives in a 64-bit game (w64/user32.m): Shift gives none, also after A was typed."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

HERE = Path(__file__).resolve().parents[2]


class TypedKeys(unittest.TestCase):
    def test_only_keys_with_a_character_type(self):
        user = (HERE / "w64/user32.m").read_text()
        code = user[user.index("static uint16_t typed_with("):user.index("U(TranslateMessage,")]
        code += next(x for x in user.splitlines() if x.startswith("U(TranslateMessage,"))
        with tempfile.TemporaryDirectory() as t:
            Path(t, "typed.c").write_text("""
#undef NDEBUG
#include <assert.h>
#include <stdint.h>
#define U(n, r, ...) static r n(__VA_ARGS__)
typedef struct { void *h; uint32_t m; uint64_t w; int64_t l; } msg64;
static uint8_t g_code[256], g_key[256]; static uint16_t g_typed[128]; static int sent;
static void post(void *h, uint32_t m, uint64_t w, int64_t l) { assert(m == 0x102 && !sent); sent = (int)w; }
""" + code + """
static int typed(uint32_t vk) { msg64 m = {0, 0x100, vk, 1}; sent = 0; TranslateMessage(&m); return sent; }
int main(void) {
    g_typed[0] = 'a'; assert(typed('A') == 'a');
    g_code[0xa0] = 56; g_key[0x10] = 0x80; assert(!typed(0x10) && !typed(0xa0));      /* Shift, after A */
    g_key[0x10] = 0; assert(!typed(0x12) && !typed(0x25) && !typed(0x70));            /* Alt, an arrow and F1, which were not seen */
    g_code['Q'] = 12; g_typed[12] = 0xe9; assert(typed('Q') == 0xe9);                 /* another layout's character */
    assert(typed('W') == 'w'); g_key[0x10] = 0x80; assert(typed('W') == 'W');         /* a message without a key */
    g_typed[0] = 0xffff; assert(!typed('A')); return 0; }                             /* it was posted with the key */
""")
            subprocess.run(["clang", "-w", f"{t}/typed.c", "-o", f"{t}/typed"], check=True)
            subprocess.run([f"{t}/typed"], check=True)


if __name__ == "__main__":
    unittest.main()
