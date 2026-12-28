"""Windows' keys for 64-bit games (w64/keys.c): against published examples and OpenSSL."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class Keys(unittest.TestCase):
    def test_keys(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp, tool = Path(tmp), "/usr/bin/openssl"
            ssl = lambda *a, **k: subprocess.run([tool, *a], check=True, capture_output=True, cwd=tmp, **k).stdout  # noqa: E731
            ssl("genrsa", "-out", "key.pem", "2048")
            modulus = ssl("rsa", "-in", "key.pem", "-noout", "-modulus").decode().strip().split("=")[1]
            plain = ssl("dgst", "-sha256", "-sign", "key.pem", input=b"abc").hex()
            salted = ssl("dgst", "-sha256", "-sigopt", "rsa_padding_mode:pss", "-sigopt", "rsa_pss_saltlen:32", "-sign", "key.pem", input=b"abc").hex()
            for check in ([], ["-fsanitize=address,undefined", "-mllvm", "-asan-globals=0"]):
                subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-w", *check, *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")), "-undefined", "dynamic_lookup", Path(__file__).with_name("keys64.c"),
                                ROOT / "w64/keys.c", ROOT / "w64/pro.c", "-framework", "Security", "-framework", "CoreFoundation", "-o", tmp / "probe"], check=True)
                run = subprocess.run([tmp / "probe", modulus, plain, salted], capture_output=True, text=True, timeout=60)
                self.assertEqual((run.returncode, run.stdout), (0, "passed\n"), run.stderr[-3000:])


if __name__ == "__main__":
    unittest.main()
