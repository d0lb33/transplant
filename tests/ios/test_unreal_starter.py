"""Launch options that the starter of an Unreal Engine game gives it: read, put into each kind of build, and used."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import plistlib
import struct
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
import unreal_starter as us  # noqa: E402

GAME = "Engine/Binaries/Win64/KilnShop-Win64-Shipping.exe"


def starter(program, line, wide=True, more=b""):
    """A program with only a header and the two resources of the engine's BootstrapPackagedGame."""
    base, start = 0x3000, 0x400
    data = [(10, 201, (program + "\0").encode("utf-16-le")), (10, 202, (line + "\0").encode("utf-16-le"))]
    names, leaves = 24, 24 + 16 + 8 * len(data)
    blob = struct.pack("<IIHHHH", 0, 0, 0, 0, 0, 1) + struct.pack("<2I", 10, names | 1 << 31)
    blob += struct.pack("<IIHHHH", 0, 0, 0, 0, 0, len(data)) + b"".join(struct.pack("<2I", n, leaves + 40 * i | 1 << 31) for i, (_, n, _) in enumerate(data))
    place = leaves + 40 * len(data)
    for i, (_, _, text) in enumerate(data):
        at = leaves + 40 * i
        blob += struct.pack("<IIHHHH", 0, 0, 0, 0, 0, 1) + struct.pack("<2I", 1033, at + 24) + struct.pack("<4I", base + place, len(text), 0, 0)
        place += len(text)
    blob += b"".join(t for _, _, t in data)
    size = 240 if wide else 224
    head = bytearray(start)
    head[:2], head[60:64], head[64:68] = b"MZ", struct.pack("<I", 64), b"PE\0\0"
    struct.pack_into("<HH12xHH", head, 68, 0x8664 if wide else 0x14C, 1, size, 0x22)
    struct.pack_into("<H", head, 88, 0x20B if wide else 0x10B)
    struct.pack_into("<2I", head, 88 + (112 if wide else 96) + 16, base, len(blob))
    struct.pack_into("<8s4I", head, 88 + size, b".rsrc", len(blob), base, len(blob), start)
    return bytes(head) + blob + more


class Starter(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.top = Path(tmp.name) / "Kiln Shop"
        (self.top / GAME).parent.mkdir(parents=True)
        (self.top / GAME).write_bytes(b"MZ")

    def put(self, name="KilnShop.exe", program=GAME.replace("/", "\\"), line="Kiln", **more):
        (self.top / name).write_bytes(starter(program, line, **more))

    def test_reads_them(self):
        self.assertEqual(us.options(self.top, GAME), [])
        (self.top / "Setup.exe").write_bytes(b"MZ" + bytes(200))
        (self.top / "Another.exe").write_bytes(starter("Other\\Binaries\\Win64\\Other-Win64-Shipping.exe", "Other"))
        self.put()
        self.assertEqual(us.options(self.top, GAME), ["Kiln"])
        self.assertEqual(us.options(self.top, self.top / GAME), ["Kiln"])
        self.put(line='..\\Kiln\\Kiln.uproject -say="two words"  "" -x', wide=False)
        self.assertEqual(us.options(self.top, GAME), ["..\\Kiln\\Kiln.uproject", "-say=two words", "-x"])
        self.put(line="")
        self.assertEqual(us.options(self.top, GAME), [])

    def test_a_game_in_a_collection(self):
        self.put()
        self.assertEqual(us.options(self.top.parent, "Kiln Shop/" + GAME), ["Kiln"])

    def test_leaves_other_programs_alone(self):
        self.put()
        (self.top / "game.exe").write_bytes(b"MZ")
        self.assertEqual(us.options(self.top, "game.exe"), [])
        self.assertEqual(us.options(self.top, "/elsewhere/Binaries/Win64/A-Win64-Shipping.exe"), [])
        whole = starter(GAME, "Kiln")
        for n in (0, 1, 63, 70, 200, 400, 1030, 1060, 1120, len(whole) - 3):       # cut off anywhere
            (self.top / "KilnShop.exe").write_bytes(whole[:n])
            self.assertEqual(us.options(self.top, GAME), [], n)

    def test_order(self):
        self.assertEqual(us.with_starter(["Kiln"], ["-x"]), ["Kiln", "-x"])
        self.assertEqual(us.with_starter(["Kiln"], ["kiln", "-x"]), ["kiln", "-x"])      # who wrote it too gets it once
        self.assertEqual(us.with_starter([], ["-x"]), ["-x"])

    def test_phone_and_catalyst_builds(self):
        import build_ios
        import build_library
        with tempfile.TemporaryDirectory() as tmp:
            build_ios.write_info_plist(tmp, "Kiln", "local.kiln", 0, starter=["Kiln"])
            self.assertEqual(plistlib.loads((Path(tmp) / "Info.plist").read_bytes())["DaisyStarterOptions"], ["Kiln"])
            build_ios.write_info_plist(tmp, "Kiln", "local.kiln", 0)
            self.assertNotIn("DaisyStarterOptions", plistlib.loads((Path(tmp) / "Info.plist").read_bytes()))
        self.assertIn("DaisyStarterOptions", build_library.KEYS)

    def test_desktop_build(self):
        import port_setup
        self.put()
        dest = self.top.parent / "port"
        dest.mkdir()
        port = {"folder": str(self.top), "exe": GAME, "title": "Kiln", "bits": 64, "files": [], "steam": "none", "steam_app_id": 0, "launch": '-w "a b"'}
        seen = []

        class Asked(Exception):
            pass

        real = subprocess.Popen

        def start(command, *a, **k):
            if any(str(c).endswith("daisy64.py") for c in command):
                seen.append(list(command))
                raise Asked
            return real(command, *a, **k)
        with mock.patch.object(port_setup.subprocess, "Popen", start), self.assertRaises(Asked):
            port_setup.build_port_mac64(dest, port, {}, lambda p: None, None)
        self.assertEqual(seen[0][seen[0].index("--args") + 1], "Kiln,-w,a b")

    def test_the_app_puts_them_first(self):
        with tempfile.TemporaryDirectory() as tmp:
            subprocess.run(["clang", "-fobjc-arc", "-Wall", "-Wno-unused-function", f"-I{ROOT / 'ios'}", Path(__file__).with_name("starter_options.m"),
                            "-framework", "Foundation", "-o", f"{tmp}/probe"], check=True)
            run = subprocess.run([f"{tmp}/probe"], capture_output=True, text=True, timeout=30)
            self.assertEqual((run.returncode, run.stdout), (0, "passed\n"), run.stderr[-2000:])


if __name__ == "__main__":
    unittest.main()
