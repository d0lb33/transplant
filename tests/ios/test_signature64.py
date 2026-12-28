"""D3DGetInputSignatureBlob's container (w64/d3dreflect.c): the input signature alone, with a checksum that Direct3D accepts."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import struct
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
PROBE = r'''
#include "d3dreflect.c"
int main(int n, char **v) { static uint8_t b[4096]; size_t k = fread(b, 1, sizeof b, stdin); uint8_t *c = malloc(k ? k : 1); memcpy(c, b, k); uint32_t z = 0; uint8_t *r = w64_input_signature(c, k, &z); if (r) fwrite(r, 1, z, stdout); free(r); free(c); return !r; }
'''


def container(*parts):
    body, places = b"", []
    for name, data in parts:
        places.append(32 + 4 * len(parts) + len(body))
        body += name + struct.pack("<I", len(data)) + data
    size = 32 + 4 * len(parts) + len(body)
    return b"DXBC" + bytes(16) + struct.pack("<III", 1, size, len(parts)) + struct.pack(f"<{len(parts)}I", *places) + body


class Signature(unittest.TestCase):
    def test_signature_alone(self):
        with tempfile.TemporaryDirectory() as tmp:
            Path(tmp, "p.c").write_text("#include <stdio.h>\n#include <stdlib.h>\n#include <string.h>\n" + PROBE)
            subprocess.run(["clang", "-arch", "arm64", "-w", "-fsanitize=address,undefined", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            "-undefined", "dynamic_lookup", f"{tmp}/p.c", "-o", f"{tmp}/p"], check=True)

            def ask(data):
                run = subprocess.run([f"{tmp}/p"], input=data, capture_output=True, timeout=30)
                self.assertIn(run.returncode, (0, 1), run.stderr[-2000:])
                return run.stdout
            for length, checksum in CHECKSUMS.items():
                signature = bytes(range(length))
                whole = container((b"RDEF", bytes(12)), (b"ISGN", signature), (b"SHEX", bytes(40)))
                made = ask(whole)
                self.assertEqual(made[:4] + made[20:], container((b"ISGN", signature))[:4] + container((b"ISGN", signature))[20:])
                self.assertEqual(made[4:20].hex(), checksum)
                for cut in range(0, len(whole), 7):
                    self.assertEqual(ask(whole[:cut]), b"")
            self.assertEqual(ask(container((b"SHEX", bytes(40)))), b"")
            wrong = bytearray(whole)
            wrong[36:40] = b"\xff\xff\xff\xff"
            self.assertEqual(ask(bytes(wrong)), b"")


# made with the same steps as 400 checksums of compiled shaders, each of which came out right; both ways to end the last block
CHECKSUMS = {44: "c6943a58fcf69f4baf90e6aafdd83c71", 36: "9837ff352c0d003ea5c60ffbf444feff"}


if __name__ == "__main__":
    unittest.main()
