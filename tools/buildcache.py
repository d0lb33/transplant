"""buildcache.py: the outputs of DAISY's slow build steps (NativeAOT's ilc for a .NET program, the lift and the C
compile of an Intel Mac program), kept by the hash of everything they were made from, so a conversion run again after
a change to DAISY's own runtime reuses them and only compiles and links what changed (minutes, not the half hour of a
whole compile). A step whose inputs changed in any byte has another key and is made again.

  DAISY_BUILD_CACHE=<folder>   where (default ~/Library/Caches/DAISY/build); "off": nothing kept or reused
  DAISY_BUILD_CACHE_GB=<n>     the most it holds (default 12); the least recently used go first
  buildcache.py --selftest"""
import sys; sys.dont_write_bytecode = True
import hashlib, os, re, shutil, subprocess, tempfile, threading, time
_lk = threading.Lock()

def root():
    r = os.environ.get('DAISY_BUILD_CACHE') or os.path.expanduser('~/Library/Caches/DAISY/build')
    return None if r == 'off' else r

def content_hash(p):
    with open(p, 'rb') as f: return hashlib.file_digest(f, 'sha256').hexdigest()

_fh = {}
def file_hash(p):
    """a file's SHA-256, remembered by path, size and modification time within this process"""
    st = os.stat(p); k = (os.path.abspath(p), st.st_size, st.st_mtime_ns)
    if k not in _fh:
        h = hashlib.sha256()
        with open(p, 'rb') as f:
            for b in iter(lambda: f.read(1 << 20), b''): h.update(b)
        _fh[k] = h.hexdigest()
    return _fh[k]

def key(*parts):
    """a key over strings, bytes and ('file', path) / ('dir', path, suffixes) parts"""
    h = hashlib.sha256()
    for p in parts:
        if isinstance(p, tuple) and p[0] == 'file': h.update(b'F' + file_hash(p[1]).encode())
        elif isinstance(p, tuple) and p[0] == 'dir':
            for dp, dn, fn in sorted(os.walk(p[1])):
                dn.sort()
                for n in sorted(fn):
                    if n.endswith(p[2]): h.update(b'D' + os.path.relpath(os.path.join(dp, n), p[1]).encode() + file_hash(os.path.join(dp, n)).encode())
        elif isinstance(p, bytes): h.update(b'B' + hashlib.sha256(p).digest())
        else: h.update(b'S' + str(p).encode() + b'\0')
    return h.hexdigest()[:40]

_driver = {}
def compiler_input(cc, src, *more, env=None):
    """a key over all a C compiler gets to see of one file: its text with every header it uses put in (from the compiler
    itself, so a header that comes to be found first counts too), and the compiler's version with the options, target and
    SDK its driver passes on. None, for the caller to take a wider key, where the text can name a file it does not contain"""
    d = (*cc, (env or os.environ).get('DEVELOPER_DIR'))
    if d not in _driver:
        r = subprocess.run([*cc, '-###', '-c', '-x', 'c', '/dev/null', '-o', '/dev/null'], capture_output=True, env=env)
        _driver[d] = r.stdout + r.stderr if not r.returncode and b' version ' in r.stderr else None
    r = subprocess.run([*cc, '-E', src], capture_output=True, env=env)
    if _driver[d] is None or r.returncode or re.search(rb'\.incbin|#\s*embed|@import|#\s*pragma\s+clang\s+module', r.stdout): return None
    return key('input 1', _driver[d], *cc, src, r.stdout, *more)

def compile_guest(cc, src, obj, env=None, wider=None):
    """compiles one C file of a translated program (tools/sign_masks.py), or takes the object of an earlier build that was
    made from exactly the same. For the Mac and for iOS alike: a change of what may be reused belongs here, not in a builder.
    wider: a key for a file whose text does not show all it uses. Returns the CompletedProcess"""
    import sign_masks
    k = (compiler_input(cc, src, ('file', sign_masks.__file__), env=env) or wider) if root() else None
    if k and get('guest-obj', k, {'o': obj}): return subprocess.CompletedProcess(cc, 0, '', '')
    r = sign_masks.compile(cc, src, obj, env=env)
    if k and r.returncode == 0: put('guest-obj', k, {'o': obj})
    return r

def get(kind, k, files):
    """copies the cached files (names) for this key into place ({name: destination}); True when all were there"""
    r = root()
    if not r: return False
    d = os.path.join(r, kind, k)
    if not all(os.path.isfile(os.path.join(d, n)) for n in files): return False
    tmp = {n: dst + '.cache-tmp' for n, dst in files.items()}
    try:
        try:
            with open(os.path.join(d, '.sums')) as f: sums = dict(l.rstrip('\n').split(' ', 1)[::-1] for l in f)
        except FileNotFoundError:
            if kind in ('lift32', 'lift64'): return False
            sums = None         # an entry of an earlier version
        for n, t in tmp.items():
            os.makedirs(os.path.dirname(os.path.abspath(t)), exist_ok=True); shutil.copyfile(os.path.join(d, n), t)
        if sums is not None and any(sums.get(n) != content_hash(t) for n, t in tmp.items()): return False   # damaged since: made again
        for n, t in tmp.items(): os.replace(t, files[n])
        os.utime(d)   # used now: the last to go
        return True
    except OSError: return False                      # another build made room meanwhile
    finally:
        for t in tmp.values():
            if os.path.exists(t): os.remove(t)

def put(kind, k, files):
    """keeps the files ({name: source}) for this key; a failure to keep them is said and the build goes on"""
    r = root()
    if not r: return
    try:
        with _lk:
            d = os.path.join(r, kind, k); os.makedirs(os.path.join(r, kind), exist_ok=True)
            t = tempfile.mkdtemp(prefix='.put-', dir=os.path.join(r, kind))
            for n, src in files.items(): shutil.copyfile(src, os.path.join(t, n))
            with open(os.path.join(t, '.sums'), 'w') as f: f.writelines(f'{content_hash(src)} {n}\n' for n, src in files.items())
            shutil.rmtree(d, ignore_errors=True); os.replace(t, d)
            prune(r)
    except OSError as e:
        print(f'buildcache: not kept ({e})', file=sys.stderr)

def prune(r):
    cap = float(os.environ.get('DAISY_BUILD_CACHE_GB') or 12) * (1 << 30)
    ents = []
    for kind in os.listdir(r):
        kd = os.path.join(r, kind)
        if not os.path.isdir(kd): continue
        for k in os.listdir(kd):
            d = os.path.join(kd, k)
            if k.startswith('.put-'):
                if time.time() - os.stat(d).st_mtime > 3600: shutil.rmtree(d, ignore_errors=True)
                continue
            size = sum(os.path.getsize(os.path.join(dp, n)) for dp, _, fn in os.walk(d) for n in fn)
            ents.append((os.stat(d).st_mtime, size, d))
    total = sum(s for _, s, _ in ents)
    for _, s, d in sorted(ents):
        if total <= cap: break
        shutil.rmtree(d, ignore_errors=True); total -= s

def selftest():
    fails = 0
    def arm(name, ok, got):
        nonlocal fails; fails += not ok; print(f'{"ok  " if ok else "FAIL"} {name}: {got}')
    with tempfile.TemporaryDirectory(prefix='buildcache-selftest.') as t:
        os.environ['DAISY_BUILD_CACHE'] = os.path.join(t, 'c'); os.environ['DAISY_BUILD_CACHE_GB'] = str(100 / (1 << 30))   # room for one 3-byte entry and its sum
        a = os.path.join(t, 'a.o'); open(a, 'wb').write(b'one')
        k1 = key('ilc', ('file', a)); put('x', k1, {'a.o': a})
        out = os.path.join(t, 'out', 'a.o')
        arm('a kept output comes back for the same inputs', get('x', k1, {'a.o': out}) and open(out, 'rb').read() == b'one', open(out, 'rb').read() if os.path.exists(out) else None)
        open(a, 'wb').write(b'two')
        k2 = key('ilc', ('file', a))
        arm('one changed byte of an input is another key: nothing reused', k2 != k1 and not get('x', k2, {'a.o': out}), (k1[:8], k2[:8]))
        put('x', k2, {'a.o': a})
        arm('over its size the least recently used entry goes', not os.path.isdir(os.path.join(t, 'c', 'x', k1)), sorted(os.listdir(os.path.join(t, 'c', 'x'))))
        os.environ['DAISY_BUILD_CACHE'] = 'off'
        arm('DAISY_BUILD_CACHE=off reuses nothing', not get('x', k2, {'a.o': out}), 'off')
    print(f'buildcache selftest: {fails} failed'); return 1 if fails else 0

if __name__ == '__main__':
    sys.exit(selftest() if sys.argv[1:] == ['--selftest'] else (print(__doc__) or 2))
