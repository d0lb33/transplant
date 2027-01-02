"""A 64-bit Unity player within a phone's addresses: smaller regions, and the unused part of a reservation given back."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest

HERE = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(HERE / "tools"))
import unity_regions as ur

# the instructions the tool changes, written out by hand (28 -> 25), and some that look alike and must stay
CHANGES = [("4881e2000000f0" "4c8bd1" "4c8bc2" "49c1e81c" "4963c0" "48c1e80c", "4881e2000000fe" "4c8bd1" "4c8bc2" "49c1e819" "4963c0" "48c1e80c"),
           ("48c1e91c", "48c1e919"), ("49c1e81c", "49c1e819"), ("48c1e11c", "48c1e119"), ("48c1e11c", "48c1e119"),
           ("49c1ec1c", "49c1ec19"), ("48c1ee1c", "48c1ee19"),
           ("4881e7000000f0", "4881e7000000fe"), ("4881e2000000f0", "4881e2000000fe"), ("4881e7000000f0", "4881e7000000fe"),
           ("498dbeffffff0f", "498dbeffffff01"), ("4881c2ffffff0f", "4881c2ffffff01"), ("4881c7ffffff0f", "4881c7ffffff01"),
           ("b800000010" "48f7f1", "b800000002" "48f7f1"), ("48c70100000010", "48c70100000002")]
# Unity 2022 and 6000: one mask and one rounding fewer, and other code for an allocator's region size
TABLE = [c for i, c in enumerate(CHANGES) if i not in (9, 12, 14)]
_gap = "90" * 62
LATER = {"2022": TABLE + [("41b800000010" + _gap + "493bc0488bc8490f47c8493bc8", "41b800000002" + _gap + "493bc0488bc8490f47c8493bc8"),
                          ("b800000010" "440fb74620" "4181e0ff070000" "483bc8" "480f47c1", "b800000002" "440fb74620" "4181e0ff070000" "483bc8" "480f47c1")],
         "6000": TABLE + [("b900000010" "483d00000010" "7702" "8bc8" "4881f900000010" "49898e00010000" "49c7860801000000000010",
                           "b900000002" "483d00000002" "7702" "8bc8" "4881f900000002" "49898e00010000" "49c7860801000000000002"),
                          ("b900000010" "48898610010000" + "90" * 44 + "4181e0ff070000" "483bc1" "480f47c8", "b900000002" "48898610010000" + "90" * 44 + "4181e0ff070000" "483bc1" "480f47c8")]}
STAY = ["ba00000010", "c1e91c", "81e2000000f0", "48c1e80c", "4881e200f0ffff"]


def player(code):
    code = code.ljust(0x10200, b"\xcc")
    head = bytearray(0x400)
    head[:2], head[60:64], head[64:68] = b"MZ", (64).to_bytes(4, "little"), b"PE\0\0"
    head[70:72] = (1).to_bytes(2, "little")
    head[88:96] = b".text\0\0\0"
    head[104:108], head[108:112] = len(code).to_bytes(4, "little"), (0x400).to_bytes(4, "little")
    return bytes(head) + code


class Regions(unittest.TestCase):
    def test_changes_the_known_instructions_and_nothing_else(self):
        old = b"\x90".join(bytes.fromhex(x) for x in [a for a, _ in CHANGES] + STAY)
        new = b"\x90".join(bytes.fromhex(x) for x in [b for _, b in CHANGES] + STAY)
        self.assertEqual(ur.patch(player(old)), player(new))

    def test_changes_later_versions(self):
        for version, changes in LATER.items():
            with self.subTest(version):
                self.assertEqual(ur.patch(player(b"\x90".join(bytes.fromhex(x) for x in [a for a, _ in changes] + STAY))),
                                 player(b"\x90".join(bytes.fromhex(x) for x in [b for _, b in changes] + STAY)))
                for i in range(1, len(changes)):        # with one place missing or twice, nothing is changed at all
                    for wrong in (changes[:i] + changes[i + 1:], changes + changes[i:i + 1]):
                        with self.assertRaises(ur.Unknown):
                            ur.patch(player(b"\x90".join(bytes.fromhex(a) for a, _ in wrong)))

    def test_refuses_a_player_it_does_not_know(self):
        for code in (b"\x90" * 64, b"\x90".join(bytes.fromhex(a) for a, _ in CHANGES[:-1]), b"\x90".join(bytes.fromhex(a) for a, _ in CHANGES + CHANGES[1:2])):
            with self.assertRaises(ur.Unknown):
                ur.patch(player(code))
        with self.assertRaises(ur.Unknown):
            ur.patch(b"not a program" * 20)

    def test_gives_back_what_an_aligned_reservation_wastes(self):
        source = (HERE / "w64/k32.c").read_text()
        body = re.search(r"static int va_trim\(.*?\n}\n", source, re.S)[0]
        with tempfile.TemporaryDirectory() as t:
            Path(t, "c.c").write_text("""#include <assert.h>
#include <mach/mach.h>
#include <stdint.h>
#include <sys/mman.h>
#include <unistd.h>
struct vae { uint64_t a, n, only, top, full; };
static int va_back(struct vae *v, uint64_t end) { return 0; }
static int w64_lend(uint64_t from, uint64_t to) { return 1; }
static int w64_spare_in(const void *p) { return 0; }
static int w64_unmap(void *p, uint64_t n) { return munmap(p, n); }
static void habit(uint64_t A) {}
""" + body + """
static int used(uint64_t a) { vm_address_t p = a; vm_size_t n; natural_t d = 0; struct vm_region_submap_info_64 i; mach_msg_type_number_t c = VM_REGION_SUBMAP_INFO_COUNT_64;
    return vm_region_recurse_64(mach_task_self(), &p, &n, &d, (void *)&i, &c) == 0 && p <= a; }
int main(void) {
    const uint64_t R = 32 << 20, want = 2 * R - 4096, all = 2 * R;
    uint8_t *big = mmap((void *)0x20000000000, 4 * R, PROT_NONE, MAP_ANON | MAP_PRIVATE, -1, 0); uint64_t b = ((uint64_t)big + R - 1) & ~(R - 1);
    /* starts 64 KB after a boundary: both ends go back */
    struct vae v = {b + 0x10000, all, want}; uint64_t part = b + R;
    assert(!va_trim(&v, part, R - 0x10000) && !va_trim(&v, part + 0x10000, R) && !va_trim(&v, v.a, R));   /* not the part a rounded address gives */
    struct vae c = {b + 0x10000, all, 0}; assert(!va_trim(&c, part, R) && c.n == all);                       /* something in it was committed */
    assert(used(v.a) && used(part + R));
    assert(va_trim(&v, part, R) && v.a == part && v.n == R && !v.only);
    assert(!used(b + 0x10000) && used(part) && used(part + R - 1) && !used(part + R) && used(b));
    assert(!va_trim(&v, part, R / 2) && v.n == R);                                                          /* an ordinary decommit later */
    return 0;
}
""")
            subprocess.run(["clang", "-w", f"{t}/c.c", "-o", f"{t}/c"], check=True)
            r = subprocess.run([f"{t}/c"], capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stderr)


if __name__ == "__main__":
    unittest.main()
