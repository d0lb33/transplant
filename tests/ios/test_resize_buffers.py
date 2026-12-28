"""ResizeBuffers is refused while the program holds the back buffer, which then stays the one the window shows (w64/d3d11.m)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

HERE = Path(__file__).resolve().parents[2]


class ResizeBuffers(unittest.TestCase):
    def test_a_held_back_buffer_is_kept(self):
        text = (HERE / "w64/d3d11.m").read_text()
        body = text[text.index("M(IDXGISwapChain, ResizeBuffers,"):text.index("#if", text.index("M(IDXGISwapChain, ResizeBuffers,"))]
        with tempfile.TemporaryDirectory() as t:
            Path(t, "r.m").write_text("""#import <QuartzCore/QuartzCore.h>
typedef struct obj { int ref; void *priv; struct obj *back; uint32_t st[20]; CAMetalLayer *layer; } obj;
#define M(I, n, r, ...) static r n(__VA_ARGS__)
#define POOL
static void end_enc(void) {} static void drop_views(obj *o) {} static void layer_changed(void) {} static void swbufs(obj *s) {} static void sw12_count(obj *s, uint32_t n) {}
static void swsize(void *h, uint32_t *w, uint32_t *g) {}
static int gone; static void c_release(obj *o) { if (!--o->ref) gone++; }
static obj made = {.ref = 1}; static int kept; static void size_stays(const obj *s) { kept++; }
static uint32_t mktex(int a, uint32_t w, uint32_t h, int b, int c, int d, uint32_t f, int e, int g, int i, int j, int k, void *l, obj **o) { *o = &made; return 0; }
""" + body + """
int main(void) {
    obj first = {.ref = 2}, s = {.ref = 1, .back = &first, .st = {640, 480}, .layer = [CAMetalLayer layer]};
    uint32_t r = ResizeBuffers(&s, 2, 800, 600, 0, 0);
    if (r != 0x887a0001u || s.back != &first || s.st[0] != 640 || first.ref != 2 || kept != 1) { puts("a held buffer was replaced"); return 1; }
    c_release(&first);
    r = ResizeBuffers(&s, 2, 800, 600, 0, 0);
    if (r || s.back != &made || s.st[0] != 800 || gone != 1 || kept != 1) { puts("a free buffer was not replaced"); return 1; }
    puts("passed"); return 0;
}
""")
            subprocess.run(["clang", "-w", "-framework", "QuartzCore", "-framework", "Foundation", f"{t}/r.m", "-o", f"{t}/r"], check=True)
            r = subprocess.run([f"{t}/r"], capture_output=True, text=True)
            self.assertIn("passed", r.stdout, r.stderr)


if __name__ == "__main__":
    unittest.main()
