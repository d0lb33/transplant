"""The log names the function of Windows that held a frame up, who waited for a lock and who had it (runtime/slow.h, ios/PerfMonitor.m)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from test_perf import perf

ROOT = Path(__file__).resolve().parents[2]


class SlowLog(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.dir = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.dir.cleanup)
        cls.probe = cls.build("probe")

    @classmethod
    def build(cls, name, *options):
        out, sdk = Path(cls.dir.name) / name, subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
        subprocess.run(["xcrun", "--sdk", "macosx", "clang", "-target", "arm64-apple-ios18.0-macabi", "-isystem", f"{sdk}/System/iOSSupport/usr/include",
                        "-iframework", f"{sdk}/System/iOSSupport/System/Library/Frameworks", "-fobjc-arc", "-O1", "-Wall", "-Werror", "-Wno-unused-function", "-Wno-unused-but-set-variable", "-DDAISY_TOUCH_CONTROLLER=1", *options,
                        *(x for f in ("UIKit", "Foundation", "QuartzCore", "Metal") for x in ("-framework", f)),
                        ROOT / "tests/ios/slow_log.m", ROOT / "ios/PerfMonitor.m", "-o", out], check=True)
        return out

    def test_recorder(self):
        r = subprocess.run([self.probe, "recorder"], capture_output=True, text=True, timeout=60)
        self.assertEqual((r.returncode, r.stdout), (0, "calls ok\nlocks ok\nthreads ok\n"), r.stderr[-3000:])
        self.assertLess(float(r.stderr.split("cost of a call: ")[1].split()[0]), 60)

    def test_races(self):
        r = subprocess.run([self.build("threads", "-fsanitize=thread")], capture_output=True, text=True, timeout=90, env={**os.environ, "TSAN_OPTIONS": "halt_on_error=0"})
        ours = [part for part in r.stderr.split("WARNING: ThreadSanitizer") if "slow.h" in part.split("Location is")[0]]
        self.assertEqual(ours, [], r.stderr[:3000])

    def test_log(self):
        r = subprocess.run([self.probe], capture_output=True, text=True, timeout=60)
        self.assertEqual(r.returncode, 0, r.stderr[-3000:])
        self.assertRegex(r.stderr, r"perf:   call: VirtualAlloc took (89|9\d|1\d\d) ms on game loader\n")
        for lock in ("a critical section", "a slim lock"):
            self.assertRegex(r.stderr, rf"perf:   lock: game main waited \d+ ms for {lock} held by game loader, in VirtualAlloc; there: [0-9a-f]+")
        self.assertRegex(r.stderr, r"perf: slow calls: VirtualAlloc \d times, \d+ ms, longest \d+ on game loader\n")
        self.assertRegex(r.stderr, r"perf:   call: XInputGetState took \d+ ms on game main\n")
        self.assertRegex(r.stderr, r"perf: slow locks: game main \d times, \d+ ms, longest \d+ held by game loader, in VirtualAlloc\n")
        self.assertRegex(r.stderr, r"700 draws, 30 passes, 0 uploads of 0 KB, 2 textures")
        log = Path(self.dir.name) / "Current.log"
        log.write_text(r.stderr)
        read, lines = perf.read([log]), []
        slow = [h for h in read["hitches"] if any(c[0] == "VirtualAlloc" for c in h["calls"])]
        self.assertEqual(len(slow), 2)
        for h in slow:
            self.assertEqual(perf.hitch_cause(h), "a slow Windows call: VirtualAlloc")
            self.assertGreater(h["parts"]["idle"], 70)
        perf.report(read, perf.Symbols(str(self.probe)), lines.append)
        text = "\n".join(lines)
        self.assertIn("VirtualAlloc took", text)
        self.assertRegex(text, r"game main waited \d+ ms for a (slim lock|critical section) held by game loader, in VirtualAlloc; there: [^\n]*busy \d+")
        self.assertRegex(text, r"Windows calls that took 5 ms or more\n +\d+ ms +\d times  VirtualAlloc, longest \d+ ms on game loader")


if __name__ == "__main__":
    unittest.main()
