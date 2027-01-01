"""Updates of the Mac app (app/transplant/Update.swift) and how a release is made and put out (release.py), with made-up apps, a server on
this Mac in place of GitHub and a stand-in for gh. Nothing goes online."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import contextlib
import functools
import hashlib
import http.server
import io
import json
import lzma
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

HERE = Path(__file__).resolve().parent
APP = HERE.parents[1] / "app/transplant"
sys.path.insert(0, str(APP))
import bundle  # noqa: E402
import release  # noqa: E402

PROGRAM = """#include <stdio.h>
#include <string.h>
int main(int n, char **a) { if (n > 1 && !strcmp(a[1], "--version")) { puts(SAYS); return 0; } return 1; }"""
GH = """#!/usr/bin/env python3
import json, os, sys
a = sys.argv[1:]
with open(os.environ["LOG"], "a") as f:
    f.write(" ".join(a) + "\\n")
tags, step = os.environ["TAGS"], a[3] if a[0] == "api" and a[1] == "-X" else ""
if step == os.environ.get("RACE"):          # another Mac is faster
    with open(tags, "a") as f:
        f.write("\\nv1.0.20\\n")
if a[0] == "release":
    print(open(tags).read())
elif a[0] == "variable":
    print("someone/parts")
elif a[2] == "DELETE":
    pass
elif step and step == os.environ["FAIL"]:
    sys.exit("GitHub says no")
elif "?name=" in step:
    print(json.dumps({"name": step.split("=")[1], "size": os.path.getsize(a[-1]) - int(os.environ["SHORT"])}))
elif a[2] == "POST":
    print(json.dumps({"id": 77, "upload_url": "https://uploads.example/77/assets{?name,label}"}))
elif "contents" in a[1]:
    print("the library")
"""
POST, UPLOAD, PATCH = "repos/d0lb33/transplant/releases", "https://uploads.example/77/assets?name=Transplant.zip", "repos/d0lb33/transplant/releases/77"


class Quiet(http.server.SimpleHTTPRequestHandler):
    asked = []

    def do_GET(self):
        self.asked.append({"path": self.path, **{k.lower(): v for k, v in self.headers.items()}})
        if "short" in self.path:                    # the connection ends early
            self.send_response(200)
            self.send_header("Content-Length", "500000")
            self.end_headers()
            self.wfile.write(b"PK" * 1000)
            self.close_connection = True
        else:
            super().do_GET()

    def log_message(self, *_):
        pass


class Updates(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.dir = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.dir.cleanup)
        cls.made = Path(cls.dir.name)
        (cls.made / "program.c").write_text(PROGRAM)
        swift = ["xcrun", "--sdk", "macosx", "swiftc", "-swift-version", "5", "-target", "arm64-apple-macos14.0"]
        jobs = [subprocess.Popen([*swift, "-parse-as-library", APP / "Update.swift", HERE / "update_probe.swift", "-o", cls.made / "probe"]),
                subprocess.Popen([*swift, APP / "release_key.swift", "-o", cls.made / "sign"])]
        for says in ("1.0.5", "1.0.9", "wrong"):
            jobs.append(subprocess.Popen(["xcrun", "--sdk", "macosx", "clang", f'-DSAYS="{says}"', cls.made / "program.c", "-o", cls.made / f"program-{says}"]))
        if any([j.wait() for j in jobs]):
            raise RuntimeError("something did not compile")
        cls.secret, cls.key = cls.probe("key")
        cls.other, _ = cls.probe("key")

    @classmethod
    def probe(cls, *args):
        return subprocess.run([cls.made / "probe", *args], capture_output=True, text=True, check=True, timeout=60).stdout.splitlines()

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name).resolve()
        self.web = self.tmp / "web"
        self.web.mkdir()
        self.place = self.tmp / "Applications Folder"
        self.place.mkdir()
        Quiet.asked = []
        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Quiet, directory=str(self.web)))
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        self.at = f"http://127.0.0.1:{server.server_port}/"
        self.app = self.fake(self.place, 5)
        self.before = self.look_at(self.app)
        self.open = self.tmp / "open"
        self.open.write_text(f'#!/bin/sh\necho "$1" >> "{self.tmp}/opened"\n[ ! -e "{self.tmp}/refuse" ] || {{ rm "{self.tmp}/refuse"; exit 1; }}\n')
        self.open.chmod(0o755)

    def fake(self, folder, build, says=None, name="io.example.transplant"):
        app = folder / "Transplant.app"
        (app / "Contents/MacOS").mkdir(parents=True)
        (app / "Contents/Resources").mkdir()
        (app / "Contents/Resources/data").write_bytes(os.urandom(200_000))
        shutil.copy(self.made / f"program-{says or f'1.0.{build}'}", app / "Contents/MacOS/Transplant")
        (app / "Contents/Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": name, "CFBundleExecutable": "Transplant", "CFBundleVersion": str(build)}))
        subprocess.run(["codesign", "--force", "--sign", "-", app], check=True, capture_output=True)
        return app

    def look_at(self, app):
        return {str(p.relative_to(app)): hashlib.sha256(p.read_bytes()).hexdigest() for p in app.rglob("*") if p.is_file()}

    def offer(self, app=None, secret=None, spoil=None, **more):
        """Puts a release on the server, signed by release_key.swift as a real one is."""
        new = self.tmp / "new"
        app = app or self.fake(new, 9)
        subprocess.run(["ditto", "-ck", "--keepParent", "--norsrc", app, self.web / "Transplant.zip"], check=True)
        data = (self.web / "Transplant.zip").read_bytes()
        update = {"version": "1.0.9", "build": 9, "system": "14.0", "url": self.at + "Transplant.zip", "size": len(data), "sha256": hashlib.sha256(data).hexdigest(),
                  "unpacked": 300_000, "page": self.at, "changes": [{"build": 9, "text": "Nine"}, {"build": 7, "text": "Seven"}, {"build": 5, "text": "Five"}], **more}
        (self.tmp / "update.txt").write_text(json.dumps(update))
        subprocess.run([self.made / "sign", "sign", self.tmp / "update.txt", self.web / "update.json"], check=True, env={**os.environ, "TRANSPLANT_UPDATE_KEY": secret or self.secret})
        self.new = self.look_at(app)
        if spoil:
            spoil()

    def install(self):
        said = self.probe("install", self.at + "update.json", self.key, str(self.app), str(self.open))
        folder = next((Path(s.split(" ", 1)[1]) for s in said if s.startswith("folder ")), None)
        end = time.monotonic() + 15
        while folder and folder.exists() and time.monotonic() < end:        # the helper removes it after the app has ended
            time.sleep(0.05)
        self.assertFalse(folder and folder.exists())
        self.assertEqual([p.name for p in self.place.iterdir()], ["Transplant.app"])
        return said

    def stays(self, problem):
        said = self.install()
        self.assertIn(f"problem {problem}", said)
        self.assertEqual(self.look_at(self.app), self.before)
        self.assertFalse((self.tmp / "opened").exists())
        return said[-1]

    def test_it_is_replaced_and_opened_again(self):
        self.offer()
        self.assertIn("installed 1.0.9", self.install())
        self.assertEqual(self.look_at(self.app), self.new)
        self.assertEqual((self.tmp / "opened").read_text().splitlines(), [str(self.app)])
        self.assertEqual(subprocess.run(["codesign", "--verify", "--deep", "--strict", self.app]).returncode, 0)
        self.assertEqual([a["path"] for a in Quiet.asked], ["/update.json", "/Transplant.zip"])
        for asked in Quiet.asked:                   # nothing about the person, the Mac or the version they have
            self.assertEqual(asked["user-agent"], "Transplant")
            self.assertLessEqual(set(asked), {"path", "host", "user-agent", "accept", "accept-language", "accept-encoding", "connection", "priority"})

    def test_the_old_one_comes_back_if_the_new_one_does_not_open(self):
        self.offer()
        (self.tmp / "refuse").write_text("")
        self.install()
        self.assertEqual(self.look_at(self.app), self.before)
        self.assertEqual(len((self.tmp / "opened").read_text().splitlines()), 2)

    def test_what_changed_since(self):
        self.offer()
        self.assertEqual(self.probe("look", self.at + "update.json", self.key, "5"), ["1.0.9 runs", "- Nine", "- Seven"])
        self.offer(app=self.tmp / "new/Transplant.app", system="15.2")
        for system, answer in (("15.1.9", "too new"), ("15.2.0", "runs"), ("16.0.0", "runs"), ("14.9.0", "too new")):
            self.assertEqual(self.probe("look", self.at + "update.json", self.key, "9", system), [f"1.0.9 {answer}"])

    def test_someone_else_signed_it(self):
        self.offer(secret=self.other)
        self.stays("notOurs")

    def test_it_was_changed_after_it_was_signed(self):
        def spoil():
            import base64
            at = self.web / "update.json"
            d = json.loads(at.read_text())
            d["update"] = base64.b64encode(base64.b64decode(d["update"]).replace(b"1.0.9", b"1.0.8")).decode()
            at.write_text(json.dumps(d))
        self.offer(spoil=spoil)
        self.stays("notOurs")
        (self.web / "update.json").write_text("<html>")
        self.stays("notOurs")

    def test_a_broken_download(self):
        def spoil():
            data = bytearray((self.web / "Transplant.zip").read_bytes())
            data[len(data) // 2] ^= 1
            (self.web / "Transplant.zip").write_bytes(data)
        self.offer(spoil=spoil)
        self.stays("damaged")
        with (self.web / "Transplant.zip").open("ab") as f:         # larger than it says
            f.write(b"x" * 2_000_000)
        self.stays("damaged")
        self.offer(app=self.tmp / "new/Transplant.app", url=self.at + "short.zip")
        self.stays("offline")
        self.offer(app=self.tmp / "new/Transplant.app", url=self.at + "gone.zip")
        self.assertIn("404", self.stays("offline"))

    def test_no_network(self):
        self.at = "http://127.0.0.1:1/"
        self.assertIn("could not reach", self.stays("offline"))

    def test_a_full_disk(self):
        self.offer(unpacked=1 << 60)
        self.stays("room")
        self.assertEqual(len(Quiet.asked), 1)       # before it fetches anything

    def test_a_folder_that_may_not_be_changed(self):
        self.offer()
        self.place.chmod(0o555)
        self.addCleanup(self.place.chmod, 0o755)
        self.assertIn(str(self.place), self.stays("place"))

    def test_an_app_that_is_not_the_right_one(self):
        for n, (build, says, name) in enumerate(((9, "wrong", "io.example.transplant"), (9, None, "io.example.other"), (5, None, "io.example.transplant"))):
            with self.subTest(says=says, name=name, build=build):
                self.offer(app=self.fake(self.tmp / f"bad{n}", build, says, name))
                self.stays("broken")
        app = self.fake(self.tmp / "changed", 9)
        (app / "Contents/Resources/data").write_text("changed after it was signed")
        self.offer(app=app)
        self.stays("broken")
        old = self.fake(self.tmp / "older", 5)      # signed by us, but not newer
        self.offer(app=old, build=5, version="1.0.5")
        self.assertIn("not newer", self.stays("broken"))

    def test_the_key_of_the_repository(self):
        public = self.tmp / "update-key.txt"
        for text, code in ((self.key, 0), ("other", 1)):
            public.write_text(text + "\n")
            r = subprocess.run([self.made / "sign", "check", public], env={**os.environ, "TRANSPLANT_UPDATE_KEY": self.secret}, capture_output=True, text=True)
            self.assertEqual(r.returncode, code)
            self.assertNotIn(self.secret, r.stdout + r.stderr)


class Release(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        (self.tmp / "bin").mkdir()
        (self.tmp / "bin/gh").write_text(GH)
        (self.tmp / "bin/gh").chmod(0o755)
        self.out = self.tmp / "out"
        self.out.mkdir()
        for n in release.FILES:
            (self.out / n).write_bytes(n.encode())
        (self.out / "update.txt").write_text(json.dumps({"version": "1.0.20", "build": 20, "system": "14.0", "page": "p", "changes": [
            {"build": 20, "text": "Twenty"}, {"build": 19, "text": "Nineteen"}, {"build": 18, "text": "Eighteen"}]}))
        self.tags = self.tmp / "tags"
        self.env = {"PATH": f"{self.tmp}/bin:{os.environ['PATH']}", "LOG": str(self.tmp / "log"), "TAGS": str(self.tags), "FAIL": "", "RACE": "-", "SHORT": "0"}

    def publish(self, tags, **env):
        self.tags.write_text("\n".join(tags))
        (self.tmp / "log").write_text("")
        said = io.StringIO()
        try:
            with mock.patch.dict(os.environ, {**self.env, **env}), contextlib.redirect_stdout(said):
                release.publish(self.out)
        finally:
            self.said = said.getvalue()
            self.asked = ["list" if line.startswith("release") else " ".join(line.split()[2:4]) for line in (self.tmp / "log").read_text().splitlines()]

    def test_it_is_out_when_everything_is_there(self):
        self.publish(["some-video", "v1.0.9", "v1.0.18"])
        uploads = [f"POST https://uploads.example/77/assets?name={n}" for n in release.FILES]
        self.assertEqual(self.asked, ["list", f"POST {POST}", *uploads, "list", f"PATCH {PATCH}"])
        self.assertIn("draft=true", (self.tmp / "log").read_text())
        text = (self.out / "notes.md").read_text()
        self.assertIn("- Twenty\n- Nineteen\n\n### Install", text)          # also those of a push that was skipped
        self.assertNotIn("Eighteen", text)
        for words in ("Privacy & Security", "Open Anyway", "macOS 14.0"):
            self.assertIn(words, text)

    def test_the_first_release_lists_no_changes(self):
        self.publish([])
        self.assertTrue((self.out / "notes.md").read_text().startswith("### Install"))

    def test_a_newer_one_is_out(self):
        for tag in ("v1.0.20", "v1.0.100"):
            self.publish(["v1.0.9", tag])
            self.assertEqual(self.asked, ["list"])

    def test_another_mac_is_faster(self):
        """Only the draft of this one goes, by its number. The other has the same tag."""
        for step, env in ((UPLOAD, {}), (PATCH, {"FAIL": PATCH})):
            self.publish(["v1.0.9"], RACE=step, **env)
            self.assertIn("from another Mac", self.said)
            self.assertEqual(self.asked[-1], f"DELETE {PATCH}")

    def test_nothing_is_left_of_one_that_failed(self):
        with self.assertRaises(SystemExit):
            self.publish([], FAIL=POST)
        self.assertEqual(self.asked, ["list", f"POST {POST}", "list"])
        for env in ({"FAIL": UPLOAD}, {"SHORT": "1"}, {"FAIL": PATCH}):
            with self.assertRaises(SystemExit):
                self.publish([], **env)
            self.assertEqual(self.asked[-1], f"DELETE {PATCH}")
        (self.out / "update.json").unlink()                                 # not signed
        with self.assertRaises(SystemExit):
            self.publish([])
        self.assertEqual(self.asked, ["list"])

    def test_from_this_mac(self):
        """What is on main on GitHub, from a copy of its own, with the key only for the step that signs."""
        hub, place, log = self.tmp / "hub", self.tmp / "made", self.tmp / "steps"
        git = ["git", "-C", hub, "-c", "user.name=a", "-c", "user.email=a@example.com", "-c", "commit.gpgsign=false"]

        def commit(text):
            subprocess.run([*git, "add", "-A"], check=True)
            subprocess.run([*git, "commit", "-q", "--allow-empty", "-m", text], check=True)
        (hub / "app/transplant/converter").mkdir(parents=True)
        (hub / "app/transplant/converter/made.json").write_text("{}")
        (hub / ".gitignore").write_text("*.xz\n/build/\n")
        (hub / "app/transplant/release_key.swift").write_text('import Foundation\nprint("the secret", terminator: "")\n')
        (hub / "app/transplant/release.py").write_text(f"""import os, sys
from pathlib import Path
lib = Path(__file__).with_name("converter") / "libmetalirconverter.dylib.xz"
with open({str(log)!r}, "a") as f: print(sys.argv[1], os.environ.get("TRANSPLANT_UPDATE_KEY"), os.environ.get("DAISY_APP"), lib.read_text().strip(), file=f)
if (Path(__file__).parents[2] / "broken").exists() and sys.argv[1] == "make": sys.exit("does not compile")
""")
        subprocess.run(["git", "init", "-q", "-b", "main", hub], check=True)
        commit("First")
        env = {**self.env, "GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": f"url.{hub.as_uri()}.insteadOf", "GIT_CONFIG_VALUE_0": "https://github.com/d0lb33/transplant.git", "DAISY_APP": "mine"}

        def start(*tags):
            self.tags.write_text("\n".join(tags))
            log.write_text("")
            r = subprocess.run([sys.executable, APP / "release.py", "now", place], env={**os.environ, **env}, capture_output=True, text=True, timeout=120)
            self.assertNotIn("the secret", r.stdout + r.stderr)
            return r.returncode, r.stdout + r.stderr, log.read_text().splitlines()
        steps = ["make None None the library", "sign the secret None the library", "publish None None the library"]
        code, said, did = start()
        self.assertEqual((code, did), (0, steps), said)
        self.assertIn("Releasing 1.0.1", said)
        self.assertIn("commits that are not on main", said)
        self.assertEqual(start("v1.0.1")[::2], (0, []))                     # out already
        (place / "source/stray.txt").write_text("left over")                # a copy with something in it is made again
        (hub / "broken").write_text("")
        commit("Second")
        code, said, did = start("v1.0.1")
        self.assertEqual((code, did), (1, steps[:1]))
        self.assertIn("does not compile", said)
        self.assertFalse((place / "source/stray.txt").exists())
        (hub / "broken").unlink()
        commit("Third")
        code, said, did = start("v1.0.1")
        self.assertEqual((code, did), (0, steps), said)
        self.assertIn("Releasing 1.0.3", said)

    def test_changes_come_from_the_history(self):
        def git(*args):
            subprocess.run(["git", "-C", self.tmp / "repo", "-c", "user.name=a", "-c", "user.email=a@example.com", "-c", "commit.gpgsign=false", *args], check=True, capture_output=True)
        (self.tmp / "repo").mkdir()
        git("init", "-b", "main")
        git("commit", "--allow-empty", "-m", "First")
        git("checkout", "-b", "side")
        git("commit", "--allow-empty", "-m", "Small step")
        git("checkout", "main")
        git("merge", "--no-ff", "side", "-m", "Merge pull request 3 from side", "-m", "Make it faster")
        git("commit", "--allow-empty", "-m", "Last")
        with mock.patch.object(release, "ROOT", self.tmp / "repo"):
            self.assertEqual(release.commits(), 4)
            self.assertEqual(release.changes(4), [{"build": 4, "text": "Last"}, {"build": 3, "text": "Make it faster"}, {"build": 1, "text": "First"}])

    def test_apples_library_is_not_in_the_project(self):
        """The app gets it from a place outside of Git. A release stops without the right one, and a copy from source goes on."""
        tracked = subprocess.run(["git", "-C", APP, "ls-files"], capture_output=True, text=True, check=True).stdout
        self.assertNotIn("libmetalirconverter", tracked)
        folder, parts, library = self.tmp / "converter", self.tmp / "parts", b"Apple's" * 100
        folder.mkdir()
        for name in ("conv12", "License.rtf", "Acknowledgements.rtf"):
            shutil.copy(APP / "converter" / name, folder)
        made = json.loads((APP / "converter/made.json").read_text())
        (folder / "made.json").write_text(json.dumps({**made, "library_sha256": hashlib.sha256(library).hexdigest()}))
        for name in ("bin/dxc", "bin/dxasm", "bin/dxbc2dxil", "lib/libdxcompiler.dylib"):
            (parts / "kit/sc" / name).parent.mkdir(parents=True, exist_ok=True)
            (parts / "kit/sc" / name).write_text("")

        def put(release_):
            engine, terms = (Path(tempfile.mkdtemp(dir=self.tmp)) for _ in range(2))
            said = io.StringIO()
            with mock.patch.object(bundle, "CONVERTER", folder), mock.patch.dict(os.environ, {"TRANSPLANT_BUILD": release_}), contextlib.redirect_stdout(said):
                bundle.converter(engine, terms, parts)
            return engine / "kit/sc", said.getvalue()
        kit, said = put("")
        self.assertFalse(kit.exists())
        self.assertIn("docs/RELEASE.md", said)
        with self.assertRaises(SystemExit):
            put("9")
        packed = folder / "libmetalirconverter.dylib.xz"
        for data in (lzma.compress(b"another"), lzma.compress(library)[:-20], b""):
            packed.write_bytes(data)
            for release_ in ("", "9"):
                with self.assertRaises(SystemExit):
                    put(release_)
        packed.write_bytes(lzma.compress(library))
        kit, said = put("9")
        self.assertEqual(((kit / "lib/libmetalirconverter.dylib").read_bytes(), said), (library, ""))

    def test_what_may_not_be_inside(self):
        app = self.tmp / "Transplant.app"
        sample = app / "Contents/Resources/Engine/games/sample/Little.exe"
        sample.parent.mkdir(parents=True)
        sample.write_text("")
        with self.assertRaises(SystemExit):         # a release without Apple's converter
            release.look_inside(app)
        library = app / "Contents/Resources/Engine/kit/sc/lib/libmetalirconverter.dylib"
        library.parent.mkdir(parents=True)
        library.write_text("")
        release.look_inside(app)
        for bad in ("Contents/Resources/Engine/kit/sys/msvcp140.dll", "Contents/Resources/game.exe", "Contents/a.p12"):
            (app / bad).parent.mkdir(parents=True, exist_ok=True)
            (app / bad).write_text("")
            with self.assertRaises(SystemExit):
                release.look_inside(app)
            (app / bad).unlink()
            if "kit" in bad:
                shutil.rmtree(app / "Contents/Resources/Engine/kit/sys")


if __name__ == "__main__":
    unittest.main()
