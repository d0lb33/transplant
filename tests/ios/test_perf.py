"""The performance monitor and tools/perf_report.py name the cause of slow frames in a program where it is known."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import contextlib, importlib.util, io, os, re, subprocess, tempfile, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
spec = importlib.util.spec_from_file_location('perf_report', os.path.join(ROOT, 'tools', 'perf_report.py'))
perf = importlib.util.module_from_spec(spec); spec.loader.exec_module(perf)


class Monitor(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.dir = tempfile.TemporaryDirectory()
        cls.probe = os.path.join(cls.dir.name, 'probe')
        sdk = subprocess.check_output(['xcrun', '--sdk', 'macosx', '--show-sdk-path'], text=True).strip()
        subprocess.run(['xcrun', '--sdk', 'macosx', 'clang', '-target', 'arm64-apple-ios18.0-macabi', '-isystem', f'{sdk}/System/iOSSupport/usr/include',
                        '-iframework', f'{sdk}/System/iOSSupport/System/Library/Frameworks', '-fobjc-arc', '-O1', '-Wall', '-Werror',
                        *(x for f in ('UIKit', 'Foundation', 'QuartzCore', 'Metal') for x in ('-framework', f)),
                        os.path.join(HERE, 'perf_monitor.m'), os.path.join(ROOT, 'ios', 'PerfMonitor.m'), '-o', cls.probe], check=True)
        r = subprocess.run([cls.probe], capture_output=True, text=True, timeout=60)
        cls.log = os.path.join(cls.dir.name, 'Current.log')
        with open(cls.log, 'w') as f: f.write(r.stderr)
        assert r.returncode == 0, r.stderr[-3000:]
        cls.read = perf.read([cls.log])

    @classmethod
    def tearDownClass(cls): cls.dir.cleanup()

    def test_windows(self):
        w = self.read['windows']
        self.assertGreaterEqual(len(w), 2)
        self.assertAlmostEqual(w[0]['fps'], 60, delta=3)
        self.assertEqual(w[0]['limit'], '60 fps cap')
        self.assertEqual(w[-1]['limit'], 'processor')           # one thread is busy all the time, the others wait
        self.assertAlmostEqual(w[-1]['threads']['game main'], w[-1]['p50'], delta=3)
        self.assertAlmostEqual(w[-1]['gpu'], 5, delta=.5)
        self.assertGreater(w[0]['ghz'], .5)
        self.assertGreater(w[0]['memory'], 5)

    def test_hitch(self):
        h = max(self.read['hitches'], key=lambda h: h['took'])
        self.assertAlmostEqual(h['took'], 120, delta=25)
        self.assertEqual(perf.hitch_cause(h), 'waiting for another thread (idle)')
        where = dict(h['where'])
        name = perf.Symbols(self.probe)
        self.assertEqual(perf.spots(where['game main'], name).most_common(1)[0][0], 'loadLevel')
        self.assertIn('semaphore', perf.spots(where['game 0x00401000'], name).most_common(1)[0][0])

    def test_report(self):
        lines = []
        perf.report(self.read, perf.Symbols(self.probe), lines.append)
        text = '\n'.join(lines)
        self.assertIn('one thread fills its core', text)
        slow = text[text.index('in slow stretches'):]
        self.assertRegex(slow, r'game main \(\d+ samples\)\n +\d+\.\d%  updateWorld')

    def test_causes(self):
        best = {'ghz': 3.3}
        base = {'limit': 'processor', 'p50': 50, 'ghz': 3.2, 'thermal': 0, 'queued': 1}
        self.assertEqual(perf.slow_cause(base, best), 'one thread fills its core')
        self.assertEqual(perf.slow_cause({**base, 'ghz': 2.4, 'thermal': 1}, best), 'the processor runs slower (warm)')
        self.assertEqual(perf.slow_cause({**base, 'queued': 20}, best), 'threads queue for a processor core')
        self.assertEqual(perf.slow_cause({**base, 'limit': 'graphics'}, best), 'the GPU is busy for the whole frame')
        self.assertEqual(perf.slow_cause({**base, 'low': True}, best), 'low power mode slows the processor')
        parts = dict.fromkeys(('shaders', 'pipelines', 'uploads', 'screen', 'draws', 'files', 'idle', 'clock'), 0)
        hitch = {'took': 90, 'usual': 33, 'parts': parts, 'ran': 85}
        self.assertEqual(perf.hitch_cause(hitch), "the game's own code")
        self.assertEqual(perf.hitch_cause({**hitch, 'ran': 30}), 'the thread was kept off its core')
        self.assertEqual(perf.hitch_cause({**hitch, 'parts': {**parts, 'pipelines': 60}}), 'making pipelines')


class Lines(unittest.TestCase):
    """The automatic resolution: down when the graphics chip or memory is short, up only after a calm time."""
    def test_steps(self):
        with tempfile.TemporaryDirectory() as d:
            exe = os.path.join(d, 'lines')
            sdk = subprocess.check_output(['xcrun', '--sdk', 'macosx', '--show-sdk-path'], text=True).strip()
            subprocess.run(['xcrun', '--sdk', 'macosx', 'clang', '-target', 'arm64-apple-ios18.0-macabi', '-isystem', f'{sdk}/System/iOSSupport/usr/include',
                            '-iframework', f'{sdk}/System/iOSSupport/System/Library/Frameworks', '-fobjc-arc', '-O1', '-Wall', '-Werror', '-I', os.path.join(ROOT, 'ios'),
                            *(x for f in ('UIKit', 'Foundation', 'QuartzCore', 'Metal') for x in ('-framework', f)),
                            os.path.join(HERE, 'lines.m'), os.path.join(ROOT, 'ios', 'PerfMonitor.m'), '-o', exe], check=True)
            r = subprocess.run([exe], capture_output=True, text=True, timeout=20)
            self.assertEqual(r.returncode, 0, r.stderr)


if __name__ == '__main__':
    unittest.main()
