"""Microsoft's installers that a build gets by itself (tools/ms_download.py), from a server on this Mac in place of Microsoft's."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import contextlib
import functools
import hashlib
import http.server
import io
import os
from pathlib import Path
import shutil
import tempfile
import threading
import unittest
from unittest import mock

import ms_download
import ms_runtime
import places

KEY = ("100", False)


class Quiet(http.server.SimpleHTTPRequestHandler):
    asked = []

    def do_GET(self):
        self.asked.append((self.path, self.headers["User-Agent"]))
        if self.path.endswith("short"):              # the connection ends early
            data = (Path(self.directory) / "file").read_bytes()
            self.send_response(200)
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data[:len(data) // 2])
            self.close_connection = True
        else:
            super().do_GET()

    def log_message(self, *_):
        pass


class Download(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.data = os.urandom(3 << 20)
        (self.tmp / "file").write_bytes(self.data)
        (self.tmp / "other").write_bytes(os.urandom(3 << 20))
        Quiet.asked = []
        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Quiet, directory=str(self.tmp)))
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        self.at = f"http://127.0.0.1:{server.server_port}/"
        self.addCleanup(shutil.rmtree, places.cache("microsoft"), True)
        self.steps = []

    def get(self, path="file", sha=None):
        packages = {KEY: (self.at + path, len(self.data), sha or hashlib.sha256(self.data).hexdigest())}
        with mock.patch.object(ms_download, "PACKAGES", packages), contextlib.redirect_stdout(io.StringIO()), \
                ms_download.allowed(lambda *step: self.steps.append(step)):
            return ms_download.get(KEY, "Microsoft Visual C++ 2010 (x86)")

    def refused(self, *args):
        with self.assertRaises(places.Problem) as e:
            self.get(*args)
        self.assertEqual([p.name for p in places.cache("microsoft").glob("*")], [])        # nothing half there
        self.assertIn("Visual C++ 2010", str(e.exception))
        self.assertIn("add it on the game's page", str(e.exception))
        return str(e.exception)

    def test_fetched_once_for_all_games(self):
        at = self.get()
        self.assertEqual(at.read_bytes(), self.data)
        self.assertEqual(self.steps[-1][1:], (len(self.data), len(self.data)))
        self.assertEqual(self.get(), at)
        self.assertEqual(Quiet.asked, [("/file", "Transplant")])            # says nothing about the person
        at.write_bytes(b"damaged")
        self.assertEqual(self.get().read_bytes(), self.data)
        self.assertEqual(len(Quiet.asked), 2)

    def test_what_cannot_be_used(self):
        self.assertIn("not the file it should be", self.refused("other"))
        self.assertIn("not the file it should be", self.refused("file", "0" * 64))
        self.refused("short")
        self.assertIn("not found", self.refused("gone"))
        self.at = "http://127.0.0.1:1/"
        self.assertIn("refused", self.refused())
        with mock.patch.object(shutil, "disk_usage", return_value=mock.Mock(free=1 << 20)):
            self.assertIn("almost full", self.refused())

    def test_a_scan_does_not_go_online(self):
        self.assertIsNone(ms_download.told)
        self.assertEqual(list(ms_runtime.from_microsoft(["msvcp100.dll"])), [])
        self.assertEqual(ms_runtime.coming("msvcp100.dll"), "Microsoft")
        self.assertEqual(ms_runtime.coming("other.dll"), "")
        with self.assertRaises(places.Problem), ms_download.allowed(lambda *_: None), contextlib.redirect_stdout(io.StringIO()):
            list(ms_runtime.from_microsoft(["msvcp100.dll"]))               # and no test does
        self.assertIsNone(ms_download.told)

    def test_every_library_has_a_package(self):
        for name in ("msvcp80.dll", "mfc90u.dll", "msvcp100.dll", "atl110.dll", "msvcp120.dll", "vcruntime140_1.dll", "concrt140.dll"):
            for wide in (False, True):
                self.assertIn(ms_runtime.package(name, wide), ms_download.PACKAGES)
        self.assertEqual(ms_runtime.package("d3dx9_43.dll"), ("directx", False))
        self.assertIsNone(ms_runtime.package("msvcp71.dll"))                # Microsoft has no installer of it
        for url, size, sha in ms_download.PACKAGES.values():
            self.assertRegex(url, r"^https://download\.(visualstudio\.)?microsoft\.com/")
            self.assertRegex(sha, "^[0-9a-f]{64}$")
            self.assertGreater(size, 1 << 20)


if __name__ == "__main__":
    unittest.main()
