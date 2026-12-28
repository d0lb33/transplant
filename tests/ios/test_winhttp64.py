"""A 64-bit game's web requests (w64/winhttp.m), against a server of our own on this computer."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import base64
import gzip
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import subprocess
import tempfile
import threading
import time
import unittest

ROOT = Path(__file__).resolve().parents[2]
BLOCK = bytes(range(256)) * 4096   # 1 MB


class Answers(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *_):
        pass

    def reply(self, code, body=b"", **headers):
        self.send_response(code)
        for k, v in headers.items():
            self.send_header(k.replace("_", "-"), v)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def answer(self):
        path = self.path.split("?")[0]
        if self.headers.get("Transfer-Encoding") == "chunked":
            sent = b""
            while (k := int(self.rfile.readline(), 16)):
                sent += self.rfile.read(k)
                self.rfile.readline()
            self.rfile.readline()
        else:
            sent = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        if path == "/redirect": self.reply(302, Location="/echo")
        elif path == "/packed": self.reply(200, gzip.compress(b"z" * 5000), Content_Encoding="gzip")
        elif path == "/cookie": self.reply(200, Set_Cookie="id=7; Path=/")
        elif path == "/private":
            if self.headers.get("Authorization") == "Basic " + base64.b64encode(b"me:secret").decode(): self.reply(200, b"welcome")
            else: self.reply(401, b"who are you?", WWW_Authenticate='Basic realm="x"')
        elif path == "/big":
            self.send_response(200)
            self.send_header("Content-Length", str(40 * len(BLOCK)))
            self.end_headers()
            for _ in range(40): self.wfile.write(BLOCK)
        elif path == "/cut":
            self.send_response(200)
            self.send_header("Content-Length", "100000")
            self.send_header("Content-Type", "application/octet-stream")
            self.end_headers()
            self.wfile.write(b"x" * 9000)
            self.close_connection = True
        elif path == "/slow":
            time.sleep(2)
            self.close_connection = True
        else:
            lines = [f"{self.command} {self.path}"] + [f"{k.lower()}: {v}" for k, v in self.headers.items()]
            self.reply(200, "\n".join(lines).encode() + b"\nprobe: end\n\n" + sent, Content_Type="text/plain", X_Answer="yes", Last_Modified="Sun, 06 Nov 1994 08:49:37 GMT")

    do_GET = do_POST = do_PUT = answer


class WinHttp(unittest.TestCase):
    def test_requests(self):
        server = ThreadingHTTPServer(("127.0.0.1", 0), Answers)
        server.daemon_threads = True
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            with tempfile.TemporaryDirectory() as tmp:
                probe = Path(tmp) / "probe"
                subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-w", "-fno-objc-arc", *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")), "-undefined", "dynamic_lookup",
                                Path(__file__).with_name("winhttp64.m"), ROOT / "w64/winhttp.m", ROOT / "w64/cert.c", "-framework", "Foundation", "-framework", "Security", "-o", probe], check=True)
                run = subprocess.run([probe, str(server.server_port)], capture_output=True, text=True, timeout=90)
                self.assertEqual((run.returncode, run.stdout), (0, "passed\n"), run.stderr[-3000:])
        finally:
            server.shutdown()
            server.server_close()


if __name__ == "__main__":
    unittest.main()
