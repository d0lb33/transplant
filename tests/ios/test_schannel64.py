"""TLS as Windows offers it to 64-bit games (w64/schannel.c, w64/cert.c), against servers of our own on this computer."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import ssl
import socketserver
import subprocess
import tempfile
import threading
import unittest

ROOT = Path(__file__).resolve().parents[2]
SSL = "/usr/bin/openssl"
CONFIG = """[ca]
default_ca = d
[d]
database = {0}/index
new_certs_dir = {0}
serial = {0}/serial
default_md = sha256
policy = p
email_in_dn = no
[p]
commonName = supplied
[req]
distinguished_name = n
[n]
[root]
basicConstraints = critical, CA:TRUE
keyUsage = critical, keyCertSign
[leaf]
basicConstraints = CA:FALSE
extendedKeyUsage = serverAuth
subjectAltName = DNS:localhost, DNS:game.test, IP:127.0.0.1
"""


class Echo(socketserver.BaseRequestHandler):
    def handle(self):
        try:
            with self.server.tls.wrap_socket(self.request, server_side=True) as s:
                while (d := s.recv(65536)):
                    s.sendall(d)
                s.unwrap()
        except (OSError, ssl.SSLError):
            pass


class Schannel(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        d = cls.dir = Path(cls.tmp.name)
        (d / "c").write_text(CONFIG.format(d))
        (d / "index").touch()
        (d / "serial").write_text("1000\n")
        run = lambda *a: subprocess.run([SSL, *map(str, a)], check=True, capture_output=True, cwd=d)
        for ca in ("root", "other"):
            run("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", f"{ca}.key", "-out", f"{ca}.pem", "-days", "30", "-subj", f"/CN=Test {ca}", "-config", "c", "-extensions", "root")
        for name, when in (("good", ("-days", "30")), ("late", ("-startdate", "20200101000000Z", "-enddate", "20200201000000Z"))):
            run("req", "-newkey", "rsa:2048", "-nodes", "-keyout", f"{name}.key", "-out", f"{name}.csr", "-subj", f"/CN={name}.test", "-config", "c")
            run("ca", "-batch", "-notext", "-config", "c", "-cert", "root.pem", "-keyfile", "root.key", "-in", f"{name}.csr", "-out", f"{name}.pem", "-extensions", "leaf", *when)
        subprocess.run(["clang", "-arch", "arm64", "-O1", "-g", "-w", "-fsanitize=address,undefined", "-fno-sanitize=function,alignment", "-mllvm", "-asan-globals=0", *(f"-I{ROOT / k}" for k in ("w64", "runtime", "runtime/arm64")), "-undefined", "dynamic_lookup",
                        Path(__file__).with_name("schannel64.c"), ROOT / "w64/cert.c", "-framework", "Security", "-framework", "CoreFoundation", "-o", d / "probe"], check=True)

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def ask(self, how, host="localhost", ca="root.pem", cert="good", least=None, most=ssl.TLSVersion.TLSv1_2):
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls.load_cert_chain(self.dir / f"{cert}.pem", self.dir / f"{cert}.key")
        tls.set_alpn_protocols(["http/1.1"])
        if least: tls.minimum_version = least
        if most: tls.maximum_version = most
        server = socketserver.ThreadingTCPServer(("127.0.0.1", 0), Echo)
        server.daemon_threads, server.tls = True, tls
        asked = []
        tls.sni_callback = lambda s, name, c: asked.append(name)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            r = subprocess.run([self.dir / "probe", how, str(server.server_address[1]), host, str(self.dir / ca) if ca else "", "127.0.0.1"], capture_output=True, text=True, timeout=60)
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr[-3000:])
            self.asked = asked
            return r.stdout.strip()
        finally:
            server.shutdown()
            server.server_close()

    def test_data_both_ways(self):
        good = "passed, closed 00090317, tls 800"
        self.assertEqual(self.ask("system"), good)
        self.assertEqual(self.asked, ["localhost"])
        self.assertEqual(self.ask("system", most=None), good)                    # a server that would like TLS 1.3 better
        self.assertEqual(self.ask("system bits"), good)                          # seven bytes at a time
        self.assertEqual(self.ask("own", host="game.test"), good)
        self.assertEqual(self.ask("system", host="127.0.0.1"), good)
        self.assertIn(self.asked, ([], [None]))                                  # an address is no name to ask for

    def test_the_system_refuses(self):
        self.assertEqual(self.ask("system", ca=None), "80090325")                # nobody this computer trusts
        self.assertEqual(self.ask("system", ca="other.pem"), "80090325")
        self.assertEqual(self.ask("system", host="evil.test"), "80090322")
        self.assertEqual(self.ask("system", cert="late"), "80090328")

    def test_a_program_that_checks_itself(self):
        self.assertNotEqual(int(self.ask("own", ca="other.pem").split()[1], 16) & 0x10020, 0)
        self.assertEqual(self.ask("own", host="evil.test"), "own 80000000")
        self.assertEqual(int(self.ask("own", cert="late").split()[1], 16) & 1, 1)

    def test_a_changed_byte_ends_it(self):
        self.assertEqual(self.ask("system spoil"), "8009030f 00090317 0")

    def test_no_older_and_no_newer_version_than_both_have(self):
        self.assertEqual(int(self.ask("system", least=ssl.TLSVersion.TLSv1_3, most=None), 16) >> 16, 0x8009)


if __name__ == "__main__":
    unittest.main()
