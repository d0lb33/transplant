import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


@unittest.skipUnless(sys.platform == "darwin", "needs Metal")
class ShaderLoopTest(unittest.TestCase):
    def test_inputs_and_outputs_by_index(self):
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp) / "shader_loop"
            subprocess.run(["clang", "-w", "-g", "-fobjc-arc", "-fsanitize=address,undefined", "-DDAISY_BUILDER",
                            "-I", ROOT / "runtime", "-o", exe, ROOT / "tests/ios/shader_loop.m",
                            ROOT / "runtime/d3d9_shader.c", "-framework", "Foundation", "-framework", "Metal"], check=True)
            r = subprocess.run([exe], capture_output=True, text=True, timeout=120)
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)


if __name__ == "__main__":
    unittest.main()
