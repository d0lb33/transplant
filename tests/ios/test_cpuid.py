"""The processor that a game sees says how long a line of its cache is: Unreal Engine divides by it."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

HERE = Path(__file__).resolve().parents[2]


class Cpuid(unittest.TestCase):
    def leaves(self, source, wide):
        text = (HERE / source).read_text()
        start = text.index("void a64_cpuid(cpu_t *c) {")
        body = text[start:text.index("\n}\n", start) + 3]
        with tempfile.TemporaryDirectory() as t:
            Path(t, "c.c").write_text(f"""#include <stdint.h>
#include <stdio.h>
#include <string.h>
enum {{EAX, ECX, EDX, EBX}};
typedef struct {{ uint{64 if wide else 32}_t r[16]; }} cpu_t;
static int a64_avx(void) {{ return 1; }}
{body}
int main(void) {{ uint32_t l[] = {{0, 1, 0x80000000, 0x80000006, 0x80000007}};
    for (int i = 0; i < 5; i++) {{ cpu_t c = {{{{l[i]}}}}; a64_cpuid(&c); printf("%u %u %u %u\\n", (uint32_t)c.r[EAX], (uint32_t)c.r[EBX], (uint32_t)c.r[ECX], (uint32_t)c.r[EDX]); }} }}
""")
            subprocess.run(["clang", "-w", f"{t}/c.c", "-o", f"{t}/c"], check=True)
            return [list(map(int, x.split())) for x in subprocess.run([f"{t}/c"], capture_output=True, text=True, check=True).stdout.splitlines()]

    def test_cache_line(self):
        for source, wide in (("w64/a64glue.c", True), ("runtime/arm64/glue.c", False)):
            with self.subTest(source):
                rows = self.leaves(source, wide)
                self.assertEqual(rows[3][2] & 0xFF, 64)
                self.assertEqual((rows[1][1] >> 8 & 0xFF) * 8, 64)   # the same length from leaf 1
                self.assertEqual(rows[4], [0, 0, 0, 0])
                if wide:
                    self.assertGreaterEqual(rows[2][0], 0x80000006)


if __name__ == "__main__":
    unittest.main()
