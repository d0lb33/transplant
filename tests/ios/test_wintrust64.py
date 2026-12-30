"""Windows file trust results, last errors, state and diagnostics."""
import sandbox  # noqa: F401
import os
from pathlib import Path
import struct
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class WinTrust(unittest.TestCase):
    def test_unsigned_and_unsupported(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            probe = folder / "probe"
            subprocess.run(["clang", "-arch", "arm64", "-O1",
                            *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            Path(__file__).with_name("wintrust64.c"), "-o", probe], check=True)
            for bits, magic, start in [(32, 0x10B, 96), (64, 0x20B, 112)]:
                image = bytearray(512)
                image[0:2] = b"MZ"
                struct.pack_into("<I", image, 60, 64)
                struct.pack_into("<4s16xH2xH", image, 64, b"PE\0\0", start + 128, magic)
                struct.pack_into("<I", image, 88 + start - 4, 16)
                (folder / "unsigned.exe").write_bytes(image)
                (folder / "truncated.exe").write_bytes(image[:100])
                # An entry alone must never turn into a successful verification.
                struct.pack_into("<II", image, 88 + start + 32, 400, 8)
                (folder / "has-directory.exe").write_bytes(image)
                for flag in ("0", "1"):
                    with self.subTest(bits=bits, logging=flag):
                        run = subprocess.run([probe], cwd=tmp, capture_output=True, text=True, timeout=10,
                                             env=dict(os.environ, W64_WINTRUST_LOG=flag))
                        self.assertEqual(run.returncode, 0, run.stderr)
                        self.assertNotIn("unsigned.exe", run.stderr)
                        self.assertEqual("wintrust call WinVerifyTrustEx" in run.stderr, flag == "1")
                        if flag == "1":
                            self.assertIn("action=1 result=0x800b0100", run.stderr)
                            self.assertIn("action=2 result=0 ", run.stderr)


if __name__ == "__main__":
    unittest.main()
