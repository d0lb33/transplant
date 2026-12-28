"""Games of more than 256 modules in the app that holds many, and module images that lie beside a game's library."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))


class Modules(unittest.TestCase):
    def test_images_of_many_modules(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe, images, short = (Path(tmp) / n for n in ("probe", "modules.img", "short.img"))
            sdk = subprocess.run(["xcrun", "--sdk", "macosx", "--show-sdk-path"], capture_output=True, text=True, check=True).stdout.strip()
            subprocess.run(["clang", "-target", "arm64-apple-ios18.0-macabi", "-isysroot", sdk, "-O1", "-g", "-w", "-DDAISY_LIBRARY_HOST=1",
                            "-include", ROOT / "runtime/game_library.h", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            "-undefined", "dynamic_lookup", Path(__file__).with_name("modules64.c"), "-o", probe], check=True)
            data = b"".join((struct.pack("<I", i) + bytes(0x5000 - 8) + struct.pack("<I", ~i & 0xffffffff)).ljust(0x8000, b"\0") for i in range(400))
            images.write_bytes(data)
            short.write_bytes(data[:-0x8000])
            run = subprocess.run([probe, images], capture_output=True, text=True, timeout=60)
            if run.stdout.startswith("skipped"):
                self.skipTest(run.stdout)
            self.assertEqual((run.returncode, run.stdout), (0, "passed\n"), run.stderr[-2000:])
            run = subprocess.run([probe, short, "damaged"], capture_output=True, text=True, timeout=60)
            self.assertEqual((run.returncode, run.stdout), (0, "refused\n"), run.stderr[-2000:])

    def test_an_archive_loses_only_its_unwind_tables(self):
        import guest_archive
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            for n in ("one", "a_name_that_is_longer_than_sixteen"):
                # a function that changes sp in a way the compact form has no code for, so that both kinds of table are there
                (tmp / f"{n}.c").write_text(f"int {n}(int n) {{ volatile char a[n]; a[0] = n; __asm__ volatile(\"\" ::: \"x27\", \"d9\"); return a[0] + 1; }}\n")
                subprocess.run(["clang", "-arch", "arm64", "-O1", "-fno-omit-frame-pointer", "-femit-dwarf-unwind=always", "-c", tmp / f"{n}.c", "-o", tmp / f"{n}.o"], check=True)
            archive = tmp / "lib.a"
            subprocess.run(["xcrun", "libtool", "-static", "-o", archive, *sorted(tmp.glob("*.o"))], check=True)
            size, objects = archive.stat().st_size, [o.read_bytes() for o in sorted(tmp.glob("*.o"))]
            self.assertGreater(guest_archive.without_unwind(archive), 0)
            self.assertEqual(archive.stat().st_size, size)
            self.assertEqual(objects, [o.read_bytes() for o in sorted(tmp.glob("*.o"))])       # the cache may have the same files
            main = tmp / "main.c"
            main.write_text("int one(int), a_name_that_is_longer_than_sixteen(int); int main(void) { return one(3) + a_name_that_is_longer_than_sixteen(4) - 9; }\n")
            subprocess.run(["clang", "-arch", "arm64", main, archive, "-Wl,-no_compact_unwind", "-o", tmp / "main"], check=True)
            self.assertEqual(subprocess.run([tmp / "main"]).returncode, 0)
            said = subprocess.run(["size", "-m", tmp / "main"], capture_output=True, text=True, check=True).stdout
            self.assertNotIn("__eh_frame", said)
            self.assertNotIn("__unwind_info", said)


if __name__ == "__main__":
    unittest.main()
