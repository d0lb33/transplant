"""Link many PE64 fault tables, then check each recovered PC and module-relative offset."""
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
            pairs, sources, tables = [], [], [".section __DATA,__const", ".p2align 3", ".globl _tables", "_tables:"]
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
            inputs = fault_rows.link_inputs(folder, pairs)
            clang("-r", "-nostdlib", *inputs, "tables.o", "-o", "combined.o")
            # Mac desktop links directly. The device and Catalyst link a
            # combined object, whose rows must survive the second link.
            for objects in (["combined.o"], [*inputs, "tables.o"]):
                clang("-Wl,-dead_strip", "check.o", *objects, "-o", "check")
                subprocess.run([folder / "check"], cwd=folder, check=True)
                sections = subprocess.check_output(["otool", "-l", "check"], cwd=folder, text=True)
                self.assertEqual(sections.count("sectname __a64rows"), 1)
                self.assertNotRegex(sections, r"sectname __m[0-9]+a\b")
