import sandbox  # noqa: F401  first: no test uses a person's folders
import hashlib
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parent.parent.parent
sys.path.insert(0, str(ROOT / "tools"))
import steamstub  # noqa: E402

OPENSSL = "/usr/bin/openssl" if os.path.isfile("/usr/bin/openssl") else None


def aes_encrypt(data, key, iv=None, ecb=False):
    cmd = [OPENSSL, "enc", "-aes-256-ecb" if ecb else "-aes-256-cbc", "-K", key.hex(), "-nopad"]
    if not ecb:
        cmd += ["-iv", iv.hex()]
    return subprocess.run(cmd, input=data, capture_output=True, check=True).stdout


def wrapped_header(plain):
    raw = bytearray(plain)
    for off in range(4, len(raw), 4):
        cur = struct.unpack_from("<I", plain, off)[0]
        prev = struct.unpack_from("<I", raw, off - 4)[0]
        struct.pack_into("<I", raw, off, cur ^ prev)
    return bytes(raw)


def stub_pe(app_id=787860, original_text=None):
    if original_text is None:
        original_text = bytes((i * 37 + 11) & 0xFF for i in range(0x100))
    assert len(original_text) == 0x100
    stolen = original_text[:16]
    key = hashlib.sha256(b"steamstub-test-key").digest()
    stored_iv = aes_encrypt(b"\0" * 16, key, ecb=True)
    plaintext = original_text[16:] + b"\x10" * 16
    ciphertext = aes_encrypt(plaintext, key, iv=stolen, ecb=False)
    header = bytearray(0xF0)
    struct.pack_into("<I", header, 0, 0x11223344)
    struct.pack_into("<I", header, 4, 0xC0DEC0DF)
    struct.pack_into("<Q", header, 8, 0x140000000)
    struct.pack_into("<Q", header, 16, 0x31F0)
    struct.pack_into("<I", header, 24, 0x3000)
    struct.pack_into("<Q", header, 32, 0x140001000)
    struct.pack_into("<I", header, 56, app_id)
    struct.pack_into("<I", header, 60, 0)
    struct.pack_into("<I", header, 64, 0x400)
    struct.pack_into("<Q", header, 72, 0x1000)
    struct.pack_into("<Q", header, 80, len(original_text))
    header[88:120] = key
    header[120:136] = stored_iv
    header[136:152] = stolen
    bind = bytearray(0x400)
    sig1 = bytes.fromhex("E8 00 00 00 00 50 53 51 52 56 57 55 41 50")
    sig2 = bytes.fromhex("48 C7 84 24 00 00 00 00 00 00 00 00 48")
    bind[:len(sig1)] = sig1
    bind[0x20:0x20 + len(sig2)] = sig2
    bind[0x100:0x1F0] = wrapped_header(header)
    out = bytearray(0xA00)
    out[:2] = b"MZ"
    struct.pack_into("<I", out, 0x3C, 0x80)
    pe = 0x80
    out[pe:pe + 4] = b"PE\0\0"
    struct.pack_into("<HH", out, pe + 4, 0x8664, 3)
    struct.pack_into("<H", out, pe + 20, 0xF0)
    opt = pe + 24
    struct.pack_into("<H", out, opt, 0x20B)
    struct.pack_into("<I", out, opt + 16, 0x31F0)
    struct.pack_into("<I", out, opt + 20, 0x1000)
    struct.pack_into("<Q", out, opt + 24, 0x140000000)
    struct.pack_into("<I", out, opt + 32, 0x1000)
    struct.pack_into("<I", out, opt + 36, 0x200)
    struct.pack_into("<I", out, opt + 56, 0x4000)
    struct.pack_into("<I", out, opt + 60, 0x400)
    struct.pack_into("<I", out, opt + 108, 16)
    sec = opt + 0xF0
    for i, (name, vsize, va, rawsize, rawptr, chars) in enumerate((
        (".text", 0x100, 0x1000, 0x100, 0x400, 0x60000020),
        (".rdata", 0x100, 0x2000, 0x100, 0x500, 0x40000040),
        (".bind", 0x400, 0x3000, 0x400, 0x600, 0xE0000020),
    )):
        q = sec + i * 40
        out[q:q + 8] = name.encode().ljust(8, b"\0")
        struct.pack_into("<IIII", out, q + 8, vsize, va, rawsize, rawptr)
        struct.pack_into("<I", out, q + 36, chars)
    out[0x400:0x500] = ciphertext
    out[0x500:0x600] = bytes(range(0x100))
    out[0x600:0xA00] = bind
    return bytes(out), original_text


@unittest.skipUnless(OPENSSL, "needs /usr/bin/openssl")
class SteamStubTest(unittest.TestCase):
    def test_inspect_finds_version_and_app_id(self):
        data, _ = stub_pe(787860)
        info = steamstub.inspect_bytes(data)
        self.assertTrue(info["protected"])
        self.assertTrue(info["supported"])
        self.assertEqual((info["architecture"], info["version"], info["app_id"]), ("x64", "3.1.2", 787860))
        self.assertTrue(info["encrypted"])

    def test_unpack_requires_ownership_before_returning_output(self):
        data, original = stub_pe(787860)
        called = []

        def verify(app_id):
            called.append(app_id)
            return True

        out, info = steamstub.unpack_bytes(data, verify=verify)
        self.assertEqual(called, [787860])
        self.assertEqual(info["app_id"], 787860)
        pe = steamstub._pe(out)
        self.assertEqual([s["name"] for s in pe["sections"]], [".text", ".rdata"])
        self.assertEqual(pe["entry"], 0x1000)
        self.assertEqual(out[0x400:0x500], original)
        self.assertNotEqual(struct.unpack_from("<I", out, pe["checksum_off"])[0], 0)

    def test_refused_ownership_leaves_no_unpacked_file(self):
        data, _ = stub_pe(787860)
        with tempfile.TemporaryDirectory() as tmp:
            src, dst = Path(tmp) / "Game.exe", Path(tmp) / "out" / "Game.exe"
            src.write_bytes(data)
            with self.assertRaisesRegex(steamstub.SteamStubError, "not verified"):
                steamstub.unpack_verified(src, dst, 787860, lambda app_id: False)
            self.assertFalse(dst.exists())

    def test_app_id_mismatch_is_rejected(self):
        data, _ = stub_pe(787860)
        called = []
        with self.assertRaisesRegex(steamstub.SteamStubError, "does not match"):
            steamstub.unpack_bytes(data, verify=lambda app_id: called.append(app_id), expected_appid=480)
        self.assertEqual(called, [])

    def test_prepare_for_build_writes_only_after_verification(self):
        data, original = stub_pe(787860)
        with tempfile.TemporaryDirectory() as tmp:
            game = Path(tmp) / "game"
            game.mkdir()
            exe = game / "Game.exe"
            exe.write_bytes(data)
            outdir = Path(tmp) / "out"
            called = []
            path, info = steamstub.prepare_for_build(exe, outdir, 787860, lambda app_id: called.append(app_id) or True)
            self.assertEqual(called, [787860])
            self.assertEqual(Path(path), outdir / "unpacked" / "Game.exe")
            self.assertEqual(steamstub.inspect(path), None)
            self.assertEqual(Path(path).read_bytes()[0x400:0x500], original)
            self.assertEqual(exe.read_bytes(), data)

    def test_unprotected_program_is_ignored(self):
        self.assertIsNone(steamstub.inspect_bytes(b"MZ" + b"\0" * 100))

    def test_prepare_paths_unpacks_every_protected_module_once_verified(self):
        data, original = stub_pe(787860)
        with tempfile.TemporaryDirectory() as tmp:
            game = Path(tmp) / "game"
            game.mkdir()
            exe, dll = game / "Game.exe", game / "Game.dll"
            exe.write_bytes(data)
            dll.write_bytes(data)
            called = []
            mapping, infos = steamstub.prepare_paths(
                [exe, dll], Path(tmp) / "out", 787860, lambda app_id: called.append(app_id) or True)
            self.assertEqual(called, [787860])
            self.assertEqual(set(mapping), {str(exe.resolve()), str(dll.resolve())})
            self.assertEqual(len(infos), 2)
            self.assertEqual(len(set(mapping.values())), 2)
            for path in mapping.values():
                self.assertIsNone(steamstub.inspect(path))
                self.assertEqual(Path(path).read_bytes()[0x400:0x500], original)

    def test_prepare_paths_rejects_different_app_ids(self):
        one, _ = stub_pe(787860)
        two, _ = stub_pe(480)
        with tempfile.TemporaryDirectory() as tmp:
            game = Path(tmp) / "game"
            game.mkdir()
            a, b = game / "A.exe", game / "B.dll"
            a.write_bytes(one)
            b.write_bytes(two)
            called = []
            with self.assertRaisesRegex(steamstub.SteamStubError, "different AppIDs"):
                steamstub.prepare_paths([a, b], Path(tmp) / "out", None, lambda app_id: called.append(app_id) or True)
            self.assertEqual(called, [])
            self.assertFalse((Path(tmp) / "out").exists())

    def test_prepare_paths_keeps_same_named_modules_apart(self):
        data, _ = stub_pe(787860)
        with tempfile.TemporaryDirectory() as tmp:
            one, two = Path(tmp) / "one" / "Game.exe", Path(tmp) / "two" / "Game.exe"
            one.parent.mkdir()
            two.parent.mkdir()
            one.write_bytes(data)
            two.write_bytes(data)
            mapping, _ = steamstub.prepare_paths([one, two], Path(tmp) / "out", 787860, lambda app_id: True)
            self.assertEqual(len(set(mapping.values())), 2)

    def test_prepare_paths_requires_verification(self):
        data, _ = stub_pe(787860)
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp) / "Game.exe"
            exe.write_bytes(data)
            with self.assertRaisesRegex(steamstub.SteamStubError, "verification is required"):
                steamstub.prepare_paths([exe], Path(tmp) / "out", 787860, None)

    def test_inspect_folder_finds_protected_dll_beside_exe(self):
        data, _ = stub_pe(787860)
        with tempfile.TemporaryDirectory() as tmp:
            game = Path(tmp) / "game"
            game.mkdir()
            (game / "Game.exe").write_bytes(data)
            (game / "Game.dll").write_bytes(data)
            (game / "Other.dll").write_bytes(b"MZ" + b"\0" * 100)
            found = steamstub.inspect_folder(game, "Game.exe")
            self.assertEqual(sorted(path.name for path, _ in found), ["Game.dll", "Game.exe"])


if __name__ == "__main__":
    unittest.main()
