"""Every settings file in games/ is accepted by the build tool, holds nothing private and is listed in games/README.md."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import os, re, subprocess, sys, tempfile, unittest

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
GAMES = os.path.join(ROOT, 'games')


class Games(unittest.TestCase):
    def test_settings(self):
        with open(os.path.join(GAMES, 'README.md')) as f: page = f.read()
        files = sorted(f for f in os.listdir(GAMES) if f != 'README.md' and os.path.isfile(os.path.join(GAMES, f)))      # tests/ios/test_mac_games.py reads the profiles in mac/
        self.assertTrue(files)
        self.assertEqual(sorted(set(re.findall(r'\]\(([\w-]+\.args)\)', page))), files)
        for name in files:
            with self.subTest(name), tempfile.TemporaryDirectory() as d:
                path = os.path.join(GAMES, name)
                with open(path) as f: lines = f.read().splitlines()
                self.assertRegex(lines[0], r'(?i)\.exe$')
                for line in lines:
                    self.assertTrue(line.strip() and not line.startswith('#'), 'blank line or comment')
                    self.assertNotRegex(line, r'^[/~]|=/|\\|/Users/|--team-id|--bundle-id')
                game = os.path.join(d, 'game'); os.mkdir(game)
                r = subprocess.run([sys.executable, '-B', os.path.join(ROOT, 'tools', 'build_ios.py'), game, os.path.join(d, 'out'), '@' + path],
                                   capture_output=True, text=True, timeout=60)
                # the options are understood; what stops the build is the empty game folder
                self.assertNotIn('usage:', r.stderr)
                self.assertNotEqual(r.returncode, 0)
                self.assertIn(lines[0], r.stdout + r.stderr)


if __name__ == '__main__':
    unittest.main()
