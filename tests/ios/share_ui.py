"""Run with the build interpreter and a booted simulator UDID. No personal games or network peers."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time

here = Path(__file__).resolve().parent
sys.path.insert(0, str(here.parents[1] / "tools"))
import build_library
import build_ios

# Compile our probe in place of the UI translation unit. It includes the real UI.
generate = build_ios.write_xcodeproj


def project(*args, **kwargs):
    sources = args[6]
    sources[:] = [(str(here / "share_ui.m") if Path(path).name == "LibraryUI.m" else path, flags)
                  for path, flags in sources]
    return generate(*args, **kwargs)


def main(udid):
    bundle = f"io.github.d0lb33.transplant.test.sharetest{os.getpid()}"

    def sim(action, *args):
        return subprocess.check_output(["xcrun", "simctl", action, udid, *args], text=True).strip()

    with tempfile.TemporaryDirectory() as out:
        build_ios.write_xcodeproj = project
        sys.argv = ["build_library.py", "app", out, "--sdk", "iphonesimulator", "--bundle-id", bundle]
        build_library.main()
        sim("install", Path(out) / "Derived/Build/Products/Release-iphonesimulator/Transplant.app")
        try:
            log = Path(sim("get_app_container", bundle, "data")) / "Documents/DAISY Logs/Current.log"
            sim("launch", bundle)
            for _ in range(150):
                if log.exists() and "share UI " in log.read_text(errors="replace"):
                    break
                time.sleep(.1)
            result = log.read_text(errors="replace")
            if "share UI passed" not in result:
                sys.exit(result[-2000:])
            print(next(line for line in result.splitlines() if "share UI passed" in line))
        finally:
            sim("uninstall", bundle)


if __name__ == "__main__":
    main(sys.argv[1])
