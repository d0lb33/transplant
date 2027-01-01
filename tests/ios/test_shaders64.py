"""64-bit builds: module addresses, Unity's shaders out of its files, stage combinations, Direct3D 11 resources."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import json
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest

HERE = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(HERE / "tools"))
import build_ios  # noqa: E402
import convert_learned_stages  # noqa: E402
import unity_shaders  # noqa: E402

VS, PS, CS = 1, 0, 5


def program(kind, body):
    code = struct.pack("<II", kind << 16 | 0x50, 2 + len(body)) + struct.pack(f"<{len(body)}I", *body)
    size = 36 + 8 + len(code)
    return b"DXBC" + bytes(16) + struct.pack("<IIII", 1, size, 1, 36) + b"SHEX" + struct.pack("<I", len(code)) + code


def lz4_literal(b):
    n, head = len(b) - 15, b"\xf0"
    while n >= 255:
        head, n = head + b"\xff", n - 255
    return head + bytes([n]) + b


def ints(*v):
    return struct.pack(f"<{len(v) + 1}I", len(v), *v)


def shader(other, d3d11, form=b""):
    """The end of a Shader object: another platform's block, then Direct3D 11's."""
    a, b = lz4_literal(other), lz4_literal(d3d11)
    one = struct.pack("<I", 1)
    return b"some parsed form\0\0\0\0" + form + ints(18, 4) + struct.pack("<I", 2) + ints(0) + ints(len(a)) \
        + struct.pack("<I", 2) + ints(len(a)) + ints(len(b)) + struct.pack("<I", 2) + ints(len(other)) + ints(len(d3d11)) \
        + struct.pack("<I", len(a) + len(b)) + a + b + bytes(-(len(a) + len(b)) % 4) + one


def serialized(objects):
    meta = b"2021.1.23f1\0" + struct.pack("<iBi", 19, 0, len(objects))
    for cls, _ in objects:
        meta += struct.pack("<iBh", cls, 0, -1) + bytes(16)
    meta += struct.pack("<i", len(objects))
    at, data = 0, b""
    for i, (_, body) in enumerate(objects):
        meta += bytes(-(48 + len(meta)) % 4)
        meta += struct.pack("<qqIi", i + 1, at, len(body), i)
        data += body + bytes(-len(body) % 8)
        at = len(data)
    start = (48 + len(meta) + 15) & ~15
    head = struct.pack(">IIII", 0, 0, 22, 0) + bytes(4) + struct.pack(">Iqqq", len(meta), start + len(data), start, 0)
    return (head + meta).ljust(start, b"\0") + data


def asset_bundle(name, content):
    info = bytes(16) + struct.pack(">I", 1) + struct.pack(">IIH", len(content), len(content), 0) \
        + struct.pack(">I", 1) + struct.pack(">qqI", 0, len(content), 4) + name + b"\0"
    head = b"UnityFS\0" + struct.pack(">I", 7) + b"5.x.x\0" + b"2021.1.23f1\0"
    size = ((len(head) + 20 + 15) & ~15) + len(info) + len(content)
    head += struct.pack(">qIII", size, len(info), len(info), 0x40)
    return head.ljust((len(head) + 15) & ~15, b"\0") + info + content


class Addresses(unittest.TestCase):
    def test_hundreds_of_plugin_modules_fit_the_device(self):
        sizes = [0x5000, 0xfff000, 0x100000, 0x4000] * 114
        at, sizes = build_ios.bases64(sizes, "iphoneos")[::-1], sizes[::-1]          # from the top down
        self.assertGreaterEqual(at[0], build_ios.DEVICE_FLOOR64)
        self.assertTrue(all(a % 0x100000 == 0 for a in at))
        for a, n, end in zip(at, sizes, at[1:] + [build_ios.DEVICE_TOP64]):
            self.assertLessEqual(a + n + 0x10000, end)
        for sdk, base in (("maccatalyst", None), ("iphonesimulator", None), ("iphoneos", 1 << 40)):
            old = build_ios.bases64(sizes, sdk, base)
            self.assertEqual(old[1] - old[0], (sizes[0] + 0x2ffffff) & ~0xffffff)

    def test_many_small_modules_fit_the_device(self):
        sizes = [0x10000, 0xfff000, 0x1000000, 0x4000] * 48
        at, sizes = build_ios.bases64(sizes, "iphoneos")[::-1], sizes[::-1]          # from the top down
        self.assertGreaterEqual(at[0], build_ios.DEVICE_FLOOR64)
        self.assertTrue(all(a % 0x1000000 == 0 for a in at))
        for a, n, end in zip(at, sizes, at[1:] + [build_ios.DEVICE_TOP64]):
            self.assertLessEqual(a + n + 0x10000, end)
        # Mac, explicit layouts and smaller device builds keep the old spacing.
        for sdk, base, modules in (("maccatalyst", None, sizes), ("iphoneos", 1 << 40, sizes)):
            old = build_ios.bases64(modules, sdk, base)
            self.assertEqual(old[1] - old[0], ((modules[0] + 0x2ffffff) & ~0xffffff))
        self.assertEqual(build_ios.bases64([0x10000] * 2, "iphoneos"), [build_ios.DEVICE_TOP64 - 0x3000000, build_ios.DEVICE_TOP64 - 0x6000000])
        with self.assertRaises(SystemExit):
            build_ios.bases64([0x2000000] * 192, "iphoneos")

    def test_a_device_gets_what_an_ios_app_has(self):
        sizes = [0x80000, 0x220F000, 0x1BB1000, 0xA5000]
        for sdk, low, high in (("iphoneos", 0x7040000000, 0x7180000000), ("iphonesimulator", 1 << 40, 1 << 41),
                               ("maccatalyst", 1 << 40, 1 << 41)):
            at = sorted(zip(build_ios.bases64(sizes, sdk), sizes))
            self.assertTrue(all(low <= a and a + n <= high for a, n in at), [hex(a) for a, _ in at])
            self.assertTrue(all(a + n <= b for (a, n), (b, _) in zip(at, at[1:])))
        self.assertEqual(build_ios.bases64([1, 1], "iphoneos", 0x900000000), [0x900000000, 0x903000000])
        with self.assertRaises(SystemExit):
            build_ios.bases64([6 << 30], "iphoneos")


class Unity(unittest.TestCase):
    def test_every_program_is_found(self):
        vs, ps, late, cs, other = (program(k, [n] * 40) for k, n in ((VS, 1), (PS, 2), (PS, 3), (CS, 4), (PS, 5)))
        with tempfile.TemporaryDirectory() as tmp:
            data, out = Path(tmp) / "X_Data", Path(tmp) / "out"
            data.mkdir()
            (data / "a.assets").write_bytes(serialized([(1, b"not a shader DXBC"), (48, shader(other, b"head" + vs + ps)),
                                                        (72, b"compute" + cs)]))
            (data / "b.bundle").write_bytes(asset_bundle(b"CAB-1", serialized([(48, shader(other, late))])))
            (data / "a.resS").write_bytes(b"\0" * 100)
            r = subprocess.run([sys.executable, "-I", "-B", HERE / "tools/unity_shaders.py", data, out],
                               capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertIn("4 Direct3D 11 programs from 3 shaders in 2 files, 0 unreadable", r.stdout)
            self.assertEqual({p.name: p.read_bytes() for p in out.glob("*.dxbc")},
                             {f"{k}_{unity_shaders.fnv(c):016x}.dxbc": c for k, c in (("vs", vs), ("ps", ps), ("ps", late), ("cs", cs))})
            self.assertEqual(json.loads((out / "stages.json").read_text()), [])


    def test_numbers_that_look_like_a_block_do_not_hide_the_programs(self):
        code = program(PS, [7] * 40)
        for platform in (0, 4):         # one platform, one block of 3 bytes: what a shader's own numbers can look like
            form = ints(platform) + ints(0) + ints(3) + ints(9) + struct.pack("<I", 3) + b"abc\0"
            self.assertEqual([unity_shaders.fnv(c) for b in unity_shaders.blobs(shader(b"other" * 9, code, form)) for _, c in unity_shaders.programs(b)],
                             [unity_shaders.fnv(code)])
        self.assertEqual(list(unity_shaders.blobs(form + bytes(64))), [None])


class Resources(unittest.TestCase):
    def test_a_library_for_another_system_is_refused(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            with self.assertRaises(SystemExit):
                build_ios.d3d11_resources(root, "iphoneos")
            (root / "shaders.metallib").write_bytes(b"MTLB\x01\x00\x02\x00\x08\x00\x00\x82")
            (root / "shaders.json").write_text("{}")
            self.assertEqual([os.path.basename(p) for p, _ in build_ios.d3d11_resources(root, "iphoneos")],
                             ["shaders.metallib", "shaders.json"])
            with self.assertRaises(SystemExit):
                build_ios.d3d11_resources(root, "iphonesimulator")
            self.assertEqual(len(build_ios.d3d11_resources(root, "maccatalyst")), 2)       # a Mac app loads an iPhone's
            (root / "shaders.metallib").write_bytes(b"MTLB\x01\x80\x02\x00\x08\x00\x00\x86")
            with self.assertRaises(SystemExit):
                build_ios.d3d11_resources(root, "iphoneos")                                # but not the other way
            (root / "shaders.metallib").write_bytes(b"MTLB\x01\x00\x02\x00\x08\x00\x00\x82")
            (root / "sc").mkdir()
            (root / "sc" / "vx_1_2.metallib").write_bytes(b"MTLB..air64-apple-macosx14.0.0")
            with self.assertRaises(SystemExit):
                build_ios.d3d11_resources(root, "iphoneos")
            (root / "shaders.metallib").write_bytes(b"MTLB\x01\x80\x02\x00\x08\x00\x00\x86")
            for mark, good in ((b"18.0.0", True), (b"18.0.0-simulator", False), (b"18.0.0-macabi", True)):
                (root / "sc" / "vx_1_2.metallib").write_bytes(b"MTLB..air64-apple-ios" + mark)
                if good:
                    self.assertEqual(len(build_ios.d3d11_resources(root, "maccatalyst")), 3)
                else:
                    with self.assertRaises(SystemExit):
                        build_ios.d3d11_resources(root, "maccatalyst")


if __name__ == "__main__":
    unittest.main()
