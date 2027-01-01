"""app/transplant/latest.py: the app is built again when something in it changed, and only then, and a build that fails changes nothing."""
import sandbox                                                                                  # noqa: F401  first: no test touches a person's folders
import contextlib
import io
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / "app/transplant")]
import bundle                                                                                   # noqa: E402
import latest                                                                                   # noqa: E402


class Latest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.place = Path(tmp.name) / "latest"
        self.sum, self.builds, self.works, self.open, self.quits, self.opened = "1", 0, True, [], True, []
        for name, to in (("PLACE", self.place), ("made_from", lambda: self.sum), ("running", self.running), ("show", self.show)):
            p = mock.patch.object(latest, name, to)
            p.start()
            self.addCleanup(p.stop)
        p = mock.patch.object(latest.subprocess, "run", self.build)
        p.start()
        self.addCleanup(p.stop)

    def build(self, command, **_):
        self.builds += 1
        app = Path(command[-1]) / "Transplant.app"
        app.mkdir(parents=True)
        (app / "sum").write_text(self.sum)
        return subprocess.CompletedProcess(command, 0 if self.works else 1)

    def running(self, quit=False):
        was = list(self.open)
        if quit and self.quits:
            self.open = []
        return was

    def show(self):
        self.opened.append((self.place / "now/Transplant.app/sum").read_text())

    def start(self, *arguments):
        with mock.patch.object(sys, "argv", ["latest.py", *arguments]), contextlib.redirect_stdout(io.StringIO()):
            latest.main()

    def test_builds_only_what_changed(self):
        self.start()
        self.start()
        self.assertEqual((self.builds, self.opened), (1, ["1", "1"]))
        self.sum = "2"
        self.start()
        self.assertEqual((self.builds, self.opened[-1]), (2, "2"))

    def test_failed_build_changes_nothing(self):
        self.start()
        self.sum, self.works = "2", False
        with self.assertRaises(SystemExit):
            self.start()
        self.assertEqual(self.opened, ["1"])
        self.start("--last")
        self.assertEqual(self.opened, ["1", "1"])
        self.assertEqual(sorted(p.name for p in self.place.iterdir()), ["log.txt", "now"])

    def test_same_app_that_is_open_is_not_closed(self):
        self.start()
        self.open = [self.place / "now/Transplant.app"]
        self.start()
        self.assertEqual(len(self.open), 1)

    def test_older_app_closes_first(self):
        self.start()
        self.open, self.sum = [self.place / "now/Transplant.app"], "2"
        self.start()
        self.assertEqual((self.open, self.opened[-1]), ([], "2"))

    def test_app_from_another_place_closes_first(self):
        self.start()
        self.open = [Path("/Applications/Transplant.app")]
        self.start()
        self.assertEqual((self.open, self.builds), ([], 1))

    def test_busy_app_stays_and_new_one_waits(self):
        self.start()
        self.open, self.sum, self.quits = [self.place / "now/Transplant.app"], "2", False
        with mock.patch.object(latest, "close", lambda: False), self.assertRaises(SystemExit):
            self.start()
        self.assertEqual((self.place / "now/Transplant.app/sum").read_text(), "1")
        self.open = []
        self.start()
        self.assertEqual((self.builds, self.opened[-1]), (2, "2"))      # it was ready, so no third build

    def test_build_only_leaves_an_open_app(self):
        self.start()
        self.open, self.sum = [self.place / "now/Transplant.app"], "2"
        self.start("--build")
        self.assertEqual((self.opened, (self.place / "now/Transplant.app/sum").read_text()), (["1"], "1"))


class MadeFrom(unittest.TestCase):
    def test_sees_everything_that_goes_in(self):
        counted = {str(p.relative_to(ROOT)) for p in latest.files()}
        names = (ROOT / "app/transplant/build.sh").read_text().split('"$here"/{')[1].split("}")[0].split(",")
        self.assertGreater(len(names), 10)
        self.assertEqual({f"app/transplant/{n}.swift" for n in names} - counted, set())
        put = set()                                                             # what bundle.py copies, up to the parts of the DAISY app
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp)
            with mock.patch.object(bundle, "daisy", side_effect=SystemExit), mock.patch.object(sys, "argv", ["bundle.py", tmp]), self.assertRaises(SystemExit):
                bundle.main()
            put = {str(p.relative_to(out / "Engine")) for p in (out / "Engine").rglob("*") if p.is_file()} - {"version.txt"}
        self.assertGreater(len(put), 100)
        self.assertEqual(put - counted, set())
        self.assertEqual({"app/transplant/converter/conv12", "app/transplant/converter/made.json"} - counted, set())

    def test_a_change_counts(self):
        was = latest.made_from()
        self.assertEqual(was, latest.made_from())
        with tempfile.NamedTemporaryFile(dir=ROOT / "app/transplant", suffix=".swift") as extra:
            self.assertNotEqual(was, latest.made_from(), extra.name)


if __name__ == "__main__":
    unittest.main()
