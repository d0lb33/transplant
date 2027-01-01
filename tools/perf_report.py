#!/usr/bin/env python3
"""Say what held the frame rate back, from a log of the iOS app.

    tools/perf_report.py Current.log [more.log ...] [--symbols App.ipa.symbols]

The logs are the ones the app's settings sheet shares. The symbols are the folder build_ios.py --ipa writes beside the
IPA; with those of the same build, code offsets become the program's functions (their names end in the original Windows
address). The result is a timeline, the causes of the slow stretches and of the hitches with the most lost time first,
and where the busiest threads were. Both files are private: keep them out of the repository."""
import argparse, bisect, os, re, subprocess, sys
from collections import Counter, defaultdict

NUM = r'(-?[\d.]+)'
WINDOW = re.compile(rf'^perf: \+{NUM}s {NUM} fps, limited by: (.+?) \| frame ms p50 {NUM} p95 {NUM} p99 {NUM} worst {NUM} \| on screen p50 {NUM} p95 {NUM} p99 {NUM}, (\d+) never shown \| GPU {NUM} \| (\d+)x(\d+) \| (\d+) hitches')
CPU = re.compile(rf'^perf: processor: {NUM} GHz on average \(fast cores {NUM} for {NUM}% of the time, others {NUM}\); {NUM} cores busy, {NUM} ms/frame queued for one; {NUM} M instructions')
DEVICE = re.compile(r'^perf: device: (\d+) MB used, (\d+) more allowed; thermal (\d)(, low power mode)?')
RESTS = re.compile(rf'^perf: rests: waiting threads (\w+), {NUM} ms/frame in such loops, {NUM} rests/frame, late {NUM} ms on average; between frames (\w+)')
HITCH = re.compile(rf'^perf: hitch \+{NUM}s {NUM} ms, usually {NUM}: (.+?); ran {NUM}; GPU {NUM}; (.*)')
SAMPLES = re.compile(r'^perf: (\d+) samples \((slow|usual)\) of (.+?):(?= |$)(.*)')
CALL = re.compile(rf'^perf:   call: (.+?) took {NUM} ms on (.+)')
LOCK = re.compile(rf'^perf:   lock: (.+?) waited {NUM} ms for (.+?)(?: held by (.+?))?(?:; there:(.*))?$')
SLOW = re.compile(r'^perf: slow (calls|locks): (.*)')
SLOWS = re.compile(rf'(.+?) (\d+) times, {NUM} ms, longest {NUM}(?: (?:on|held by) (.*))?$')
AT = re.compile(r'^perf:   (.+?) was at(.*)')
THREADS = re.compile(r'(?:^perf: threads, ms/frame:|,) (.+?) ([\d.]+) \(priority -?\d+\)')
SPOT = re.compile(r' ([0-9a-f]+)(?:<(.*?)>)?\*(\d+)')


class Symbols:
    def __init__(self, folder):
        self.at, self.name = [], []
        files = [os.path.join(d, f) for d, _, fs in os.walk(folder) for f in fs] if os.path.isdir(folder) else [folder]
        for path in sorted(files, key=lambda f: -os.path.getsize(f)):
            r = subprocess.run(['xcrun', 'nm', '-n', '--defined-only', '-arch', 'arm64', path], capture_output=True, text=True)
            rows = [l.split(None, 2) for l in r.stdout.splitlines()]
            rows = [(int(x[0], 16), x[2]) for x in rows if len(x) == 3 and x[1] in 'tT']
            if rows:
                base = min((int(l.split()[0], 16) for l in r.stdout.splitlines() if l.endswith(('__mh_execute_header', '__mh_dylib_header'))),
                           default=0x100000000 if rows[0][0] >= 0x100000000 else 0)        # the engine of a library app starts at 0
                self.at, self.name = [a - base for a, _ in rows], [n for _, n in rows]
                return
        raise SystemExit(f'{folder}: no symbols for arm64 in it')

    def __call__(self, offset):
        i = bisect.bisect_right(self.at, offset) - 1
        return self.name[i].lstrip('_') if i >= 0 else f'{offset:x}'


def read(paths):
    log = {'windows': [], 'hitches': [], 'samples': [], 'build': [], 'slow': []}
    for path in paths:
        w = h = None
        with open(path, errors='replace') as f:
            for line in f:
                line = line.rstrip('\n')
                if line.startswith('DAISY ') and ' | image=' in line:
                    log['build'].append(' | '.join(line.split(' | ')[:3])); continue
                if not line.startswith('perf: '): continue
                if m := WINDOW.match(line):
                    g = m.groups()
                    w = dict(zip(('at', 'fps', 'limit', 'p50', 'p95', 'p99', 'worst', 's50', 's95', 's99', 'lost', 'gpu', 'w', 'h', 'hitches'),
                                 [x if i == 2 else float(x) for i, x in enumerate(g)]), threads={}, log=path)
                    log['windows'].append(w); h = None
                elif (m := CPU.match(line)) and w:
                    w.update(zip(('ghz', 'fast', 'share', 'slowghz', 'cores', 'queued', 'work'), map(float, m.groups())))
                elif (m := DEVICE.match(line)) and w:
                    w.update(memory=int(m[1]), left=int(m[2]), thermal=int(m[3]), low=bool(m[4]))
                elif (m := RESTS.match(line)) and w:
                    w.update(spin=m[1], spinning=float(m[2]), clock=m[5])
                elif line.startswith('perf: threads') and w:
                    w['threads'] = {n: float(v) for n, v in THREADS.findall(line)}
                elif m := HITCH.match(line):
                    parts = {k: float(v) for k, v in (x.rsplit(' ', 1) for x in m[4].split(', '))}
                    h = dict(at=float(m[1]), took=float(m[2]), usual=float(m[3]), parts=parts, ran=float(m[5]), gpu=float(m[6]), counts=m[7], where=[], calls=[], locks=[])
                    log['hitches'].append(h)
                elif (m := CALL.match(line)) and h is not None:
                    h['calls'].append((m[1], float(m[2]), m[3]))
                elif (m := LOCK.match(line)) and h is not None:
                    h['locks'].append((m[1], float(m[2]), m[3], m[4] or '', m[5] or ''))
                elif m := SLOW.match(line):
                    for x in m[2].split('; '):
                        if y := SLOWS.match(x): log['slow'].append((m[1], y[1], int(y[2]), float(y[3]), float(y[4]), y[5] or ''))
                elif (m := AT.match(line)) and h is not None:
                    h['where'].append((m[1], m[2]))
                elif m := SAMPLES.match(line):
                    log['samples'].append((m[2], m[3], m[4]))
    return log


def spots(text, name):
    """a sampled thread's places, by function; time inside a system call is the call's, with who made it"""
    c = Counter()
    for off, system, n in SPOT.findall(text):
        who = name(int(off, 16)) if int(off, 16) else ''
        c[(f'{system} from {who}' if who else system) if system else who] += int(n)
    return c


def slow_cause(w, best):
    """why this stretch ran below the best: the first reason its own numbers show"""
    if w['limit'].startswith('graphics'): return 'the GPU is busy for the whole frame'
    if w.get('low'): return 'low power mode slows the processor'
    if w['limit'].startswith('processor'):
        if w.get('ghz') and best.get('ghz') and w['ghz'] < .88 * best['ghz']:
            return f'the processor runs slower ({"hot" if w.get("thermal", 0) > 1 else "warm" if w.get("thermal") else "not hot"})'
        if w.get('queued', 0) > .25 * w['p50']: return 'threads queue for a processor core'
        return 'one thread fills its core'
    return 'threads wait for each other, for files or for the screen'


def hitch_cause(h):
    """the largest measured part of the frame; the game's own code when none of them explains the lost time"""
    lost, parts = h['took'] - h['usual'], dict(h['parts'])
    name = {'shaders': 'making shaders', 'pipelines': 'making pipelines', 'uploads': 'uploading textures and buffers',
            'screen': 'waiting for the GPU or the screen', 'draws': 'encoding draws', 'files': 'reading files',
            'idle': 'waiting for another thread (idle)', 'clock': 'waiting on the clock'}
    call = max(h.get('calls', ()), key=lambda c: c[1], default=None)
    if call and call[1] > .4 * lost: return f'a slow Windows call: {call[0]}'
    lock = max(h.get('locks', ()), key=lambda k: k[1], default=None)
    if lock and lock[1] > .4 * lost: return 'waiting for a lock'
    if not any(parts.values()) and not h['ran']: return 'not measured by this renderer'
    k = max(parts, key=parts.get)
    if parts[k] > .4 * lost: return name[k]
    if h['ran'] < .6 * h['took']: return 'the thread was kept off its core'
    return "the game's own code"


def report(log, name=None, out=print):
    ws = log['windows']
    for b in dict.fromkeys(log['build']): out(b)
    if not ws: raise SystemExit('No perf lines: the log is from a build before the performance monitor, or no frame was shown.')
    name = name or (lambda off: f'{off:x}')
    play = [w for w in ws if w['p50'] > 0]
    if not play: raise SystemExit('No frames were shown.')
    out(f'\n{len(ws) * 5} s measured. Frame rate: ' + ', '.join(f'{100 * n / len(play):.0f}% {k}' for k, n in Counter(
        '55+ fps' if w['fps'] >= 55 else '28-55 fps' if w['fps'] >= 28 else '20-28 fps' if w['fps'] >= 20 else 'under 20 fps' for w in play).most_common()))
    out(f'\n{"time":>7} {"fps":>5} {"p95":>5} {"worst":>5} {"GPU":>5} {"GHz":>5} {"cores":>5} {"queue":>5} {"MB":>5} heat  limited by')
    step = max(1, len(play) // 40)
    for i in range(0, len(play), step):
        w = min(play[i:i + step], key=lambda w: w['fps'])        # the slowest of the stretch
        out(f'{w["at"]:7.0f} {w["fps"]:5.1f} {w["p95"]:5.0f} {w["worst"]:5.0f} {w["gpu"]:5.1f} {w.get("ghz", 0):5.2f} {w.get("cores", 0):5.1f} {w.get("queued", 0):5.1f} '
            f'{w.get("memory", 0):5} {w.get("thermal", 0):4}  {w["limit"]}')

    good = sorted(w['p50'] for w in play)[len(play) // 10]
    fine = [w for w in play if w['p50'] < 1.12 * good]
    best = {k: sum(w.get(k, 0) for w in fine) / len(fine) for k in ('ghz', 'gpu', 'work')}
    causes, lost = Counter(), Counter()
    for w in play:
        if w['p50'] >= 1.12 * good or w['p95'] > 1.4 * good:
            c = slow_cause(w, best); causes[c] += 1; lost[c] += max(0, 5 * (1 - good / w['p50']))
    out(f'\nSlow stretches (the usual good frame is {good:.1f} ms): {sum(causes.values())} of {len(play)}')
    for c, s in lost.most_common(): out(f'  {causes[c] * 5:4} s  {c}')
    by, time = Counter(), Counter()
    for h in log['hitches']: c = hitch_cause(h); by[c] += 1; time[c] += h['took'] - h['usual']
    out(f'\nHitches: {len(log["hitches"])}')
    for c, t in time.most_common(): out(f'  {by[c]:4}  {t:6.0f} ms lost  {c}')
    for h in sorted(log['hitches'], key=lambda h: h['usual'] - h['took'])[:5]:
        out(f'  +{h["at"]:.0f} s: {h["took"]:.0f} ms, {hitch_cause(h)}; {h["counts"]}')
        for call, ms, thread in h['calls'][:3]: out(f'      {call} took {ms:.0f} ms on {thread}')
        for thread, ms, what, held, text in h['locks'][:3]:
            there = ', '.join(f'{k} {n}' for k, n in spots(text, name).most_common(3))
            out(f'      {thread} waited {ms:.0f} ms for {what}' + (f' held by {held}' if held else '') + (f'; there: {there}' if there else ''))
        for thread, text in h['where'][:3]:
            out(f'      {thread}: ' + ', '.join(f'{k} {n}' for k, n in spots(text, name).most_common(3)))

    for kind, title in (('calls', 'Windows calls that took 5 ms or more'), ('locks', 'Threads that waited 5 ms or more for a lock')):
        times, ms, most = Counter(), Counter(), {}
        for k, what, n, total_ms, longest, who in log['slow']:
            if k != kind: continue
            times[what] += n; ms[what] += total_ms
            if longest > most.get(what, (0, ''))[0]: most[what] = longest, who
        if ms: out(f'\n{title}')
        for what, t in ms.most_common(10):
            who = most[what][1]
            out(f'  {t:7.0f} ms  {times[what]:4} times  {what}, longest {most[what][0]:.0f} ms' + (f'{", held by" if kind == "locks" else " on"} {who}' if who else ''))

    total = defaultdict(Counter)
    for kind, thread, text in log['samples']: total[kind, thread].update(spots(text, name))
    for kind in ('slow', 'usual'):
        rows = sorted((t for t in total if t[0] == kind), key=lambda t: -sum(total[t].values()))[:4]
        if rows: out(f'\nWhere the busiest threads were in {"slow" if kind == "slow" else "good"} stretches')
        for t in rows:
            n = sum(total[t].values())
            out(f'  {t[1]} ({n} samples)')
            for k, v in total[t].most_common(12):
                if v > .01 * n: out(f'    {100 * v / n:5.1f}%  {k}')
    rested = {(w.get('spin'), w.get('clock')) for w in play} - {(None, None)}
    if len(rested) > 1:
        out('\nWith each setting of the rests (waiting threads, between frames)')
        for r in sorted(rested, key=str):
            x = [w for w in play if (w.get('spin'), w.get('clock')) == r]
            out(f'  {r[0]:>4}, {r[1]:>4}: {sum(w["fps"] for w in x) / len(x):5.1f} fps, {sum(w.get("ghz", 0) for w in x) / len(x):.2f} GHz, {sum(w.get("cores", 0) for w in x) / len(x):.1f} cores, {len(x) * 5} s')


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('logs', nargs='+')
    ap.add_argument('--symbols', help='the .symbols folder of the same build')
    a = ap.parse_args()
    report(read(a.logs), Symbols(a.symbols) if a.symbols else None)


if __name__ == '__main__':
    main()
