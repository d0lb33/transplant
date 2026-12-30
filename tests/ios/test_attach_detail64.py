"""An opt-in, bounded trace of Windows x64 API calls during DLL initialization."""
import sandbox  # noqa: F401
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class AttachDetail(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        cls.probe = Path(tmp.name) / "probe"
        subprocess.run(["clang", "-arch", "arm64", "-O1", "-w", "-undefined", "dynamic_lookup",
                        *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                        Path(__file__).with_name("attach_detail64.c"),
                        *(ROOT / "w64" / f for f in ("a64glue.c", "k32.c", "disk_memory.c")),
                        "-o", cls.probe], check=True)

    def trace(self, target="EXAMPLE.DLL", detail="1", limit=""):
        env = {k: v for k, v in os.environ.items() if not k.startswith("W64_")}
        for key, value in (("LOG", target), ("DETAIL", detail), ("LIMIT", limit)):
            if value:
                env["W64_ATTACH_" + key] = value
        run = subprocess.run([self.probe], capture_output=True, text=True, timeout=10, env=env)
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertNotIn("private-content", run.stderr)
        self.assertNotIn("Outside", run.stderr)
        return run.stderr

    def test_requires_both_flags_and_matching_dll(self):
        for target in ("", "different.dll"):
            log = self.trace(target=target)
            self.assertNotIn("w64: detail", log)
            self.assertNotIn("w64: attach", log)
        for detail in ("", "0", "yes"):
            log = self.trace(detail=detail)
            self.assertNotIn("w64: detail", log)
            self.assertIn("returned calls=16", log)

    def test_inputs_outputs_and_errors(self):
        log = self.trace()
        lines = [s for s in log.splitlines() if s.startswith("w64: detail example.dll #")]
        self.assertEqual(len(lines), 32)
        for n in range(16):
            self.assertIn(f"#{n+1} TLS enter ", lines[2*n])
            self.assertIn(f"#{n+1} TLS leave ", lines[2*n+1])
            self.assertRegex(lines[2*n+1], r"last-error=123->5 elapsed-ns=\d+")
        self.assertIn("disposition=0x3 flags=0x80 template=0x4d", lines[0])
        self.assertIn(r'input="d\\\"x"', lines[0])
        self.assertIn("rax=0xffffffffffffffff", lines[1])
        self.assertIn(r'output="A\u000a\u96ea"', lines[3])
        self.assertIn("required=9", lines[5])
        self.assertIn("transferred=7", lines[7])
        self.assertIn("size=<unreadable>", lines[9])
        self.assertIn("needed=16 capacity=8 short=1 handles=0x12340000", lines[11])
        self.assertNotIn("abcdef01", lines[11])
        self.assertIn('output="sample"', lines[13])
        self.assertNotIn("output=", lines[15])
        self.assertIn("ordinal=123", lines[16])
        self.assertIn('symbolName="ExampleName"', lines[18])
        self.assertIn(r'input="sample\x0afile"', lines[20])
        self.assertIn("attributes=0x20 created=8589934593", lines[23])
        self.assertIn("size=34359738377 links=10 index=0xb0000000c", lines[23])
        self.assertIn('input="' + 'x' * 384 + '"<truncated>', lines[24])
        self.assertIn('input="end"', lines[26])
        self.assertIn("address=0x82008", lines[28])
        self.assertIn("base=0x82000 allocation=0x80000 initial=0x80 region=4096", lines[29])
        self.assertIn("state=0x1000 protection=0x20 type=0x1000000", lines[29])
        self.assertIn("arch=9 page=4096 min=0x10000 max=0x7ffffffeffff", lines[31])
        self.assertIn("mask=0xf processors=4 granularity=65536", lines[31])
        self.assertIn("returned entered=16 omitted=0", log)

    def test_limit_keeps_summary_and_calls(self):
        log = self.trace(limit="2")
        self.assertEqual(log.count("w64: detail example.dll #"), 4)
        self.assertIn("returned entered=16 omitted=14", log)
        self.assertIn("returned calls=16", log)
        self.assertIn("returned entered=16 omitted=0", self.trace(limit="-1"))


if __name__ == "__main__":
    unittest.main()
