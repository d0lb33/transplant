"""Import this first in every test: everything of Transplant is then in a temporary folder, for this process and all it starts.
tools/places.py refuses any other place while a test runs, so one that forgets this fails before it can touch a person's games.
sandbox.sh does the same for shell scripts."""
import atexit
import os
from pathlib import Path
import shutil
import sys
import tempfile

if not os.environ.get("TRANSPLANT_TEST"):
    folder = tempfile.mkdtemp(prefix="transplant-tests-")
    atexit.register(shutil.rmtree, folder, True)
    os.environ.update(TRANSPLANT_TEST="1", TRANSPLANT_ID="io.github.d0lb33.transplant.test",
                      **{f"TRANSPLANT_{n.upper()}": f"{folder}/{n}" for n in ("home", "support", "containers", "sync", "logs")},
                      TRANSPLANT_DEVICES=f"{folder}/support/devices.plist")
    os.environ.pop("DAISY_BUILD_CACHE", None)

tools = str(Path(__file__).resolve().parents[2] / "tools")
if tools not in sys.path:
    sys.path.insert(0, tools)
