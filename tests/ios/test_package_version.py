"""Which packages an app of many games takes: those of its own version and of older ones that still fit (runtime/library_version.json)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
import build_library  # noqa: E402
import rebuild_ios  # noqa: E402

PROBE = """#import <Foundation/Foundation.h>
%s
int main(int n, char **a) { @autoreleasepool { for (int i = 1; i < n; i++) puts(daisy_library_accepts(i == 1 ? nil : @(a[i])) ? "yes" : "no"); } }
"""


class Version(unittest.TestCase):
    def test_the_record_is_about_the_headers_as_they_are(self):
        self.assertIsNotNone(build_library.abi_record(), "A header that the version of a package covers was changed. Read \"about\" in "
                             f"runtime/library_version.json and update it. The headers' sum is now {rebuild_ios.digest(*build_library.SHARED)[:16]}.")

    def test_an_edit_that_nobody_judged_makes_a_new_version(self):
        with tempfile.TemporaryDirectory() as tmp:
            header, record = Path(tmp) / "a.h", Path(tmp) / "version.json"
            header.write_text("int a;\n")
            with mock.patch.object(build_library, "SHARED", [header]), mock.patch.object(build_library, "VERSION", record):
                first = rebuild_ios.digest(header)[:16]
                record.write_text(json.dumps({"headers": first, "version": "1" * 16, "fits": ["2" * 16]}))
                self.assertEqual(build_library.abi(), "1" * 16)
                self.assertEqual(build_library.abi_defines(), [f"DAISY_ABI=0x{'1' * 16}ull", f"DAISY_ABI_FITS=0x{'1' * 16}ull,0x{'2' * 16}ull"])
                header.write_text("long a;\n")
                new = rebuild_ios.digest(header)[:16]
                self.assertNotIn(new, (first, "1" * 16))
                self.assertEqual((build_library.abi(), build_library.abi_defines()), (new, [f"DAISY_ABI=0x{new}ull", f"DAISY_ABI_FITS=0x{new}ull"]))

    def test_what_the_app_takes(self):
        source = (ROOT / "ios/Library.m").read_text()
        part = source[source.index("#ifndef DAISY_ABI_FITS"):source.index("/* nil, or why this version of Transplant can not run the game. */")]
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "probe"
            (Path(tmp) / "probe.m").write_text(PROBE % part)
            subprocess.run(["clang", "-fobjc-arc", "-framework", "Foundation", "-DDAISY_ABI=0x0a00000000000001ull", "-DDAISY_ABI_FITS=0x0a00000000000001ull,0xb000000000000002ull",
                            probe.with_suffix(".m"), "-o", probe], check=True)
            cases = {"nil": "no", "0a00000000000001": "yes", "0a00000000000001-mac2": "yes", "0a00000000000001-img1": "yes", "b000000000000002": "yes", "b000000000000002-mac2": "yes",
                     "b000000000000002-mac1": "no", "c000000000000003": "no", "0A00000000000001": "no", "a00000000000001": "no", "": "no", "zz00000000000001": "no"}
            said = subprocess.run([probe, *cases], capture_output=True, text=True, check=True).stdout.split()
            self.assertEqual(dict(zip(cases, said)), cases)


if __name__ == "__main__":
    unittest.main()
