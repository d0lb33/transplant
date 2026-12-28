"""Link many PE64 fault tables, then check each recovered PC and module-relative offset."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import platform
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
import fault_rows  # noqa: E402


class FaultRows(unittest.TestCase):
    def test_one_module_keeps_its_inputs(self):
        pairs = [("mark_a.c", "begin.o"), ("m5_a64/m5a_map.c", "map.o"), ("mark_z.c", "end.o")]
        self.assertEqual(fault_rows.link_inputs(None, pairs), ["begin.o", "map.o", "end.o"])

    def test_split_module_is_rejected(self):
        pairs = [(f"src/m{i}_a64/part.c", f"{j}.o") for j, i in enumerate((1, 2, 1))]
        with tempfile.TemporaryDirectory() as folder, self.assertRaisesRegex(ValueError, "contiguous"):
            fault_rows.link_inputs(folder, pairs)

    @unittest.skipUnless(sys.platform == "darwin" and platform.machine() == "arm64", "Apple silicon linker")
    def test_many_modules(self):
        # Match the sections and relocations emitted by pinned.h and the
        # boundary references in lift_a64.py. Include empty tables and modules
        # split across objects, in a different order from their numeric IDs.
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            pairs, sources = [], []
            tables = [".section __DATA,__const", ".p2align 3", ".globl _tables", "_tables:"]
            for i in sorted(range(191), key=str):
                for j in range(2 if i == 12 else 1):
                    name = f"part{i}_{j}"
                    sources.append(name + ".s")
                    pairs.append((f"src/m{i}_a64/{name}.c", name + ".o"))
                    code = [".text", f".globl _pc{i}_{j}", f"_pc{i}_{j}:", "1: ret"]
                    if i not in (0, 11, 99):
                        code += [f".section __TEXT,__m{i}a", ".p2align 2", f".long 1b - ., {2*i+j}"]
                    (folder / sources[-1]).write_text("\n".join(code) + "\n")
                tables += [f".quad section$start$__TEXT$__m{i}a, section$end$__TEXT$__m{i}a",
                           f".quad _pc{i}_0, " + (f"_pc{i}_1" if i == 12 else "0"), f".quad {i}"]
            (folder / "tables.s").write_text("\n".join(tables) + "\n")
            (folder / "check.c").write_text("""
#include <stdint.h>
#include <assert.h>
struct row { int32_t pc; uint32_t offset; };
extern const struct table { const struct row *start, *end; uintptr_t pc[2], id; } tables[];
int main(void) {
    for (int k = 0; k < 191; k++) {
        const struct table *t = &tables[k];
        int i = t->id, n = i == 0 || i == 11 || i == 99 ? 0 : i == 12 ? 2 : 1;
        assert((uintptr_t)t->end - (uintptr_t)t->start == n * sizeof(struct row));
        for (int j = 0; j < n; j++) {
            const struct row *r = t->start + j;
            assert((uintptr_t)r + r->pc == t->pc[j]);
            assert(r->offset == i * 2 + j);
        }
    }
}
""")
            def clang(*args):
                subprocess.run(["clang", *args], cwd=folder, check=True)

            clang("-c", "check.c", "tables.s", *sources)
            partial = fault_rows.link_inputs(folder, pairs, partial=True)
            clang("-r", "-nostdlib", *partial, "tables.o", "-o", "combined.o")
            # Mac desktop links directly. The device and Catalyst link a
            # combined object, whose rows must survive the second link.
            for objects in (["combined.o"], [*fault_rows.link_inputs(folder, pairs), "tables.o"]):
                clang("-Wl,-dead_strip", "check.o", *objects, "-o", "check")
                subprocess.run([folder / "check"], cwd=folder, check=True)
                sections = subprocess.check_output(["otool", "-l", "check"], cwd=folder, text=True)
                self.assertEqual(sections.count("sectname __a64rows"), 1)
                self.assertNotRegex(sections, r"sectname __m[0-9]+a\b")

    @unittest.skipUnless(sys.platform == "darwin" and platform.machine() == "arm64", "Apple silicon linker")
    def test_branch_across_large_guest(self):
        # Real C objects have subsections. Force a branch across 144 MiB,
        # beyond B/BL's reach, so ld must insert an island inside the guest.
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            pairs = []
            for i in range(9):
                name = f"part{i}"
                module = i // 3
                pairs.append((f"m{module}_a64/{name}.c", name + ".o"))
                (folder / (name + ".s")).write_text(f""".subsections_via_symbols
.text
.private_extern _pc{i}
_pc{i}:
1: ret
.long {i}
.space 16777208
.section __TEXT,__m{module}a
.p2align 2
.long 1b - ., {i}
""")
            (folder / "entry.s").write_text(".text\n.globl _main\n_main: b _far\n")
            (folder / "far.c").write_text("""
#include <assert.h>
#include <stdint.h>
struct row { int32_t pc; uint32_t offset; };
extern const struct row a[] __asm__("section$start$__TEXT$__m1a");
extern const struct row b[] __asm__("section$end$__TEXT$__m1a");
extern void pc4(void);
extern void pc0(void);
extern void pc8(void);
int far(void) {
    assert((uintptr_t)pc8 - (uintptr_t)pc0 >= (128u << 20));
    assert((uintptr_t)b - (uintptr_t)a == 3 * sizeof(*a));
    assert((uintptr_t)&a[1] + a[1].pc == (uintptr_t)pc4 && a[1].offset == 4);
    return 0;
}
""")
            def clang(*args):
                subprocess.run(["clang", *args], cwd=folder, check=True)

            clang("-c", "entry.s", "far.c", *(f"part{i}.s" for i in range(9)))
            # The guest map lives in the combined object and can reference
            # private guest blocks. Keep only the branch itself outside it.
            inputs = fault_rows.link_inputs(folder, pairs, partial=True)
            clang("-r", "-nostdlib", *inputs, "far.o", "-o", "combined.o")
            header = subprocess.check_output(["otool", "-hv", "combined.o"], cwd=folder, text=True)
            self.assertIn("SUBSECTIONS_VIA_SYMBOLS", header)
            symbols = subprocess.check_output(["nm", "combined.o"], cwd=folder, text=True)
            self.assertIn("_pc4", symbols)
            clang("-Wl,-dead_strip", "entry.o", "combined.o", "-o", "check")
            subprocess.run([folder / "check"], cwd=folder, check=True)
