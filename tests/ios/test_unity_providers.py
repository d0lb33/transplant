"""Provider selection through the generated ARM64 bridge and Windows loader."""
import sandbox  # noqa: F401
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

import places
import port_setup
import rebuild_ios
import unity_gen
import variants64

ROOT = Path(__file__).resolve().parents[2]


class UnityProviders(unittest.TestCase):
    def test_pinvoke(self):
        self.run_loader(True)

    def test_no_bridge(self):
        self.run_loader(False)

    def run_loader(self, bridge):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            probe = home / "probe"
            (home / "bridge.c").write_text(unity_gen.bridge_c(["mono_jit_init_version"] if bridge else []))
            thunks, _ = unity_gen.thunks_c([], [(name, "answer", "i(i)") for name in ("a/sample.dll", "b/sample.dll")])
            (home / "thunks.c").write_text(thunks)
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-I" + tmp,
                            *([] if bridge else ["-DWITHOUT_BRIDGE"]),
                            *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            "-undefined", "dynamic_lookup", Path(__file__).with_name("unity_providers64.c"),
                            ROOT / "w64/loader.c", ROOT / "w64/disk_memory.c", home / "thunks.c", "-o", probe], check=True)
            result = subprocess.run([probe], capture_output=True, text=True, timeout=20)
            self.assertEqual((result.returncode, result.stdout), (0, "passed\n"), result.stderr)

    def test_rebuild_uses_active_set(self):
        with tempfile.TemporaryDirectory() as tmp:
            for standalone, files in ((True, "blocks"), (False, "blocks"), (False, "none")):      # none: built with --no-zip
                dest = Path(tmp).resolve() / ("manual" if standalone else "Library/Settings")
                dest.mkdir(parents=True, exist_ok=True)
                (dest / "port.json").write_text("{}")
                out = places.build_set(dest, places.MAC, variants64.variant_id("A")) / "mac" / files / "App"
                (out / "src64").mkdir(parents=True)
                (out / "variant-build.json").write_text(json.dumps(dict(name="A", target="mac", sdk="")))
                with mock.patch.object(sys, "argv", ["rebuild_ios.py", str(out), "build"]), \
                        mock.patch.object(variants64, "active", return_value=("A", {})) as active, \
                        mock.patch.object(port_setup, "build") as build:
                    rebuild_ios.main()
                    build.assert_called_once_with(dest, "mac", no_zip=files == "none")
                    active.return_value = ("B", {})
                    with self.assertRaisesRegex(SystemExit, "Select this file set"):
                        rebuild_ios.main()
                    self.assertEqual(build.call_count, 1)
