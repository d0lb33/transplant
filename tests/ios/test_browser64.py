"""A 64-bit game's Chromium window (libcef.dll) on the system's web view (w64/cef.m), against a small server of our own."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from concurrent.futures import ThreadPoolExecutor
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import subprocess
import tempfile
import threading
import unittest

ROOT = Path(__file__).resolve().parents[2]


class Pages(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        if self.path == "/cut":
            return self.close_connection
        go = {"/moved": "/landed?code=7", "/to-app": "made-up-app://done?code=9"}.get(self.path)
        body = b"" if go else b"<title>The first</title>A page"
        self.send_response(302 if go else 200 if self.path == "/first" else 404)
        if go:
            self.send_header("Location", go)
        if self.path == "/first":
            self.send_header("Set-Cookie", "visited=yes")
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


class Browser(unittest.TestCase):
    def test_pages(self):
        server = ThreadingHTTPServer(("127.0.0.1", 0), Pages)
        server.daemon_threads = True
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        def run(check):
            with tempfile.TemporaryDirectory() as tmp:
                subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-w", "-DW64_BROWSER_TEST", *check, *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")), "-undefined", "dynamic_lookup",
                                Path(__file__).with_name("browser64.m"), ROOT / "w64/cef.m", "-framework", "Cocoa", "-o", Path(tmp) / "probe"], check=True)
                return subprocess.run([Path(tmp) / "probe", str(server.server_port)], capture_output=True, text=True, timeout=90)

        with ThreadPoolExecutor(2) as both:
            for done in both.map(run, ([], ["-fsanitize=address,undefined", "-mllvm", "-asan-globals=0"])):
                self.assertEqual((done.returncode, done.stdout), (0, "passed\n"), done.stderr[-3000:])


if __name__ == "__main__":
    unittest.main()
