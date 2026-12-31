"""A program that asks its system for a file gets the one from iOS' picker (runtime/file_panel.h): Mac games, 32-bit and 64-bit."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


def between(text, start, end):
    at = text.index(start)
    return text[at:text.index(end, at)]


class FilePanel(unittest.TestCase):
    def test_what_programs_ask_and_get(self):
        w32, w64 = (ROOT / "ios/user32_uikit.m").read_text(), (ROOT / "w64/menu.h").read_text()
        code = {"CHOOSE32": between(w32, "static uint32_t chooseFile(", "NATIVE(comdlg32, GetOpenFileNameA"),
                "OFN64": between(w64, "static int ofn(uint8_t *p", "/* the newer file dialogs"),
                "WINPATH64": between(w64, "static NSString *winpath(", "\n"),
                "WIN2HOST": between((ROOT / "runtime/support.c").read_text(), "static char *win2host_raw(", "#if TARGET_OS_IOS ||")}
        text = Path(__file__).with_name("file_panel.m").read_text()
        for name, body in code.items():
            text = text.replace(f"\n{name}\n", f"\n{body}\n")
        sdk = subprocess.run(["xcrun", "--show-sdk-path"], capture_output=True, text=True, check=True).stdout.strip()
        with tempfile.TemporaryDirectory() as tmp:
            source, probe = Path(tmp) / "p.m", Path(tmp) / "p"
            source.write_text(text)
            for arc in ("-fobjc-arc", "-fno-objc-arc"):
                subprocess.run(["xcrun", "clang", "-target", "arm64-apple-ios17.0-macabi", "-isysroot", sdk, "-iframework", f"{sdk}/System/iOSSupport/System/Library/Frameworks", "-w", arc,
                                "-fsanitize=address", f"-I{ROOT}", *(x for f in ("UIKit", "Foundation", "UniformTypeIdentifiers") for x in ("-framework", f)), source, "-o", probe], check=True)
                run = subprocess.run([probe], capture_output=True, text=True, timeout=60)
                self.assertEqual((run.returncode, run.stdout), (0, "ok\n"), run.stderr[-3000:])


if __name__ == "__main__":
    unittest.main()
