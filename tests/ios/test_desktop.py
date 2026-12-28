"""A game is told a desktop size it knows, lying down, whatever the screen and however it is held."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import os, subprocess, tempfile, unittest

HERE = os.path.dirname(os.path.abspath(__file__))


class Desktop(unittest.TestCase):
    def test_sizes(self):
        with tempfile.TemporaryDirectory() as d:
            exe = os.path.join(d, 'desktop')
            subprocess.run(['clang', '-Wall', '-Werror', os.path.join(HERE, 'desktop.c'), '-o', exe], check=True)
            r = subprocess.run([exe], capture_output=True, text=True, timeout=10)
        self.assertEqual((r.returncode, r.stdout), (0, ''))


if __name__ == '__main__': unittest.main()
