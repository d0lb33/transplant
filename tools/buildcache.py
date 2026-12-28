"""buildcache.py: the outputs of DAISY's slow build steps (NativeAOT's ilc for a .NET program, the lift and the C
compile of an Intel Mac program), kept by the hash of everything they were made from, so a conversion run again after
a change to DAISY's own runtime reuses them and only compiles and links what changed (minutes, not the half hour of a
whole compile). A step whose inputs changed in any byte has another key and is made again.

  DAISY_BUILD_CACHE=<folder>   where (default ~/Library/Caches/DAISY/build); "off": nothing kept or reused
  DAISY_BUILD_CACHE_GB=<n>     the most it holds (default 12); the least recently used go first
  buildcache.py --selftest"""
import sys; sys.dont_write_bytecode = True
import ctypes, fcntl, gzip, hashlib, json, time, os, re, shlex, shutil, subprocess, tempfile, zlib
from contextlib import contextmanager, ExitStack

_clone = getattr(ctypes.CDLL(None), 'clonefile', None)

def root():
    r = os.environ.get('DAISY_BUILD_CACHE') or os.path.expanduser('~/Library/Caches/DAISY/build')
    return None if r == 'off' else os.path.abspath(r)

def content_hash(p):
    with open(p, 'rb') as f: return hashlib.file_digest(f, 'sha256').hexdigest()

_fh = {}
def file_hash(p):
    """a file's SHA-256, remembered by path, size and modification time within this process"""
    st = os.stat(p); k = (os.path.abspath(p), st.st_size, st.st_mtime_ns, st.st_ctime_ns)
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
_BEGAN = re.compile(rb'("-f(?:debug|coverage)-compilation-dir=)[^"]*')
def _driver_of(cc, env, began='/'):
    """what the compiler's driver passes on for these options, with its version, or None. It also names the folder that the
    build was started in, for debugging data. A part without such data is the same from anywhere, so began stands there: the
    Transplant app starts a build in /, and one from a terminal finds the same parts"""
    d = (*cc, (env or os.environ).get('DEVELOPER_DIR'))
    if d not in _driver:
        r = subprocess.run([*cc, '-###', '-c', '-x', 'c', '/dev/null', '-o', '/dev/null'], capture_output=True, env=env)
        _driver[d] = r.stdout + r.stderr if not r.returncode and b' version ' in r.stderr else None
    said = _driver[d]
    if said is None or b'"-debug-info-kind' in said: return said
    return _BEGAN.sub(lambda m: m[1] + os.fsencode(began), said)

def _preprocessed(cc, src, more, env, began='/'):
    """(the key of compiler_input, the text it was made from), or None"""
    driver = _driver_of(cc, env, began)
    r = subprocess.run([*cc, '-E', src], capture_output=True, env=env)
    if driver is None or r.returncode or re.search(rb'\.incbin|#\s*embed|@import|#\s*pragma\s+clang\s+module', r.stdout): return None
    return key('input 1', driver, *cc, src, r.stdout, *more), r.stdout

def compiler_input(cc, src, *more, env=None):
    """a key over all a C compiler gets to see of one file: its text with every header it uses put in (from the compiler
    itself, so a header that comes to be found first counts too), and the compiler's version with the options, target and
    SDK its driver passes on. None, for the caller to take a wider key, where the text can name a file it does not contain"""
    return (_preprocessed(cc, src, more, env) or (None,))[0]

# compiler_input runs the preprocessor, seconds for a large file, and a build of a large game asks for thousands. So the
# files it read are remembered with their hashes, beside the key it gave. While all of them are the same, and every place
# the compiler looked for a header still has one or has none, the preprocessor would write the same text again. Anything
# this cannot be sure of is not remembered, and the preprocessor runs as before.
_INCLUDE = re.compile(rb'^[ \t]*#[ \t]*(?:include|include_next|import)\b[ \t]*(.*)$', re.M)
_HAS = re.compile(rb'\b__has_include(?:_next)?\b(?:[ \t]*\([ \t]*([^)\n]*))?')
_NO_HAS = re.compile(rb'^[ \t]*#[ \t]*(?:define[ \t]+__has_include.*|if(?:n?def)[ \t]+__has_include.*)$|\bdefined[ \t]*\(?[ \t]*__has_include\w*', re.M)
_NAMED = re.compile(rb'<([^<>\n]+)>|"([^"\n]+)"')
_MARKER = re.compile(rb'^# \d+ "([^"\n]*)"', re.M)
_DIRS = {'-I', '-iquote', '-isystem', '-internal-isystem', '-internal-externc-isystem', '-idirafter', '-c-isystem'}
_ELSEWHERE = {'-include-pch', '-fmodules', '-ivfsoverlay', '-iwithprefix', '-iwithprefixbefore', '-iprefix'}   # headers from other places

def _search_dirs(driver):
    """the folders the compiler looks in for headers, from the driver's words, or None"""
    line = [l for l in driver.decode('utf-8', 'surrogateescape').splitlines() if '"-cc1"' in l]
    if len(line) != 1: return None
    try: words = shlex.split(line[0])
    except ValueError: return None
    if any(w in _ELSEWHERE or w.startswith('-fmodule-') or w.endswith('.hmap') for w in words): return None
    return list(dict.fromkeys(d for w, d in zip(words, words[1:]) if w in _DIRS))

def _places(names, dirs):
    """which of the places where these headers could be have one, as one hash"""
    return hashlib.sha256(bytes(os.path.isfile(os.path.join(d, n)) for d in dirs for n in names)).hexdigest()

def _what_it_read(driver, src, text, began):
    """the files behind one preprocessed text and the names they ask for, or None if that is not certain"""
    dirs = _search_dirs(driver)
    paths = {m for m in _MARKER.findall(text) if not m.startswith(b'<')} | {os.fsencode(src)}
    if dirs is None or any(b'\\' in p or b'.framework/' in p for p in paths): return None
    files, names = {}, set()
    for p in sorted(map(os.fsdecode, paths)):
        try:
            st = os.stat(p)
            if max(st.st_mtime_ns, st.st_ctime_ns) >= began: return None         # it can have changed since the compiler read it
            with open(p, 'rb') as f: body = f.read().replace(b'\\\r\n', b'').replace(b'\\\n', b'')
            files[p] = file_hash(p)
        except OSError: return None
        if re.search(rb'__(?:DATE|TIME|TIMESTAMP)__|__has_embed', body): return None
        for asked in _INCLUDE.findall(body) + _HAS.findall(_NO_HAS.sub(b'', body)):
            m = _NAMED.match(asked)
            if not m: return None
            names.add(os.fsdecode(m[1] or m[2]))
    ends = tuple('/' + os.path.basename(n) for n in names)
    if any(p != src and not ('/' + p).endswith(ends) for p in files): return None      # one that came in some other way
    dirs = list(dict.fromkeys(dirs + [os.path.dirname(p) for p in files]))
    return dict(files=files, names=sorted(names), dirs=dirs, places=_places(sorted(names), dirs))

# An iPhone and Mac Catalyst run the same ARM64 code: for both, clang gets the same options but for the system's name and
# the folder of its SDK, and what it makes differs in one number that names the system. So a part made for one serves the
# other, if those options and the whole text with its headers are the same but for where the files lie. That also finds
# a part that another output folder or checkout made. The simulator has other options, so its parts stay apart by themselves.
_SYSTEMS = {'': 2, '-macabi': 6}                     # PLATFORM_IOS and PLATFORM_MACCATALYST
_TRIPLE = re.compile(r'(arm64-apple-ios[\d.]+)(-macabi)?')
_LINE = re.compile(rb'^# \d+ "[^"\n]*".*\n', re.M)

def _cc1(driver):
    """(the compiler's own options without its folders, its target without the system, the system), or None"""
    lines = driver.decode('utf-8', 'surrogateescape').splitlines()
    run = [l for l in lines if '"-cc1"' in l]
    if len(run) != 1: return None
    try: words = shlex.split(run[0])
    except ValueError: return None
    after = dict(zip(words, words[1:]))
    target, sdk = _TRIPLE.fullmatch(after.get('-triple', '')), after.get('-isysroot')
    if not target or not sdk or any(w.startswith(('-debug-info-kind', '-include', '-fmodule')) or w in _ELSEWHERE for w in words): return None
    kept, skip = [], False
    for w in words:
        if skip: skip = False
        elif w in _DIRS: skip = True                 # the text has what was found there
        elif not w.startswith(('-fdebug-compilation-dir', '-fcoverage-compilation-dir')):
            kept.append(target[1] if w == target[0] else w.replace(sdk, '<SDK>'))
    return [l for l in lines if ' version ' in l] + kept, target[2] or ''

def _same_input(driver, src, text, more):
    """a key that is the same for a part of an iPhone's build and of a Mac Catalyst build, wherever they are, or None"""
    found = _cc1(driver)
    return key('same 1', *found[0], os.path.basename(src), _LINE.sub(b'', text), *more) if found else None

def _for_system(obj, system):
    """names another system in a Mach-O object, or False if it is not an object as expected"""
    with open(obj, 'r+b') as f:
        head = f.read(32)
        if len(head) < 32 or head[:4] != b'\xcf\xfa\xed\xfe' or int.from_bytes(head[4:8], 'little') != 0x100000c: return False
        count, size = (int.from_bytes(head[k:k + 4], 'little') for k in (16, 20))
        commands, at, found = f.read(size), 0, []
        for _ in range(count):
            if at + 8 > len(commands): return False
            what, n = (int.from_bytes(commands[at + k:at + k + 4], 'little') for k in (0, 4))
            if n < 8: return False
            if what == 0x32: found.append(at)        # LC_BUILD_VERSION
            at += n
        if len(found) != 1 or int.from_bytes(commands[found[0] + 8:found[0] + 12], 'little') not in _SYSTEMS.values(): return False
        f.seek(32 + found[0] + 8); f.write(_SYSTEMS[system].to_bytes(4, 'little'))
    return True

def has(kind, k):
    r = root()
    return bool(r and k) and os.path.isdir(os.path.join(r, kind, k))

def _named(same):
    """the object that is kept for a key of _same_input, or None"""
    if not has('guest-same', same): return None
    with tempfile.TemporaryDirectory() as t:
        note = os.path.join(t, 'of')
        if not get('guest-same', same, {'of': note}): return None
        with open(note) as f: return f.read()

def _name(same, k):
    with tempfile.TemporaryDirectory() as t:
        note = os.path.join(t, 'of')
        with open(note, 'w') as f: f.write(k)
        put('guest-same', same, {'of': note})

def _from_other(cc, same, obj, env):
    """takes the object that a build for the other system, or in another folder, made from the same"""
    k = _named(same)
    if not has('guest-obj', k): return False
    parent = os.path.dirname(os.path.abspath(obj))
    os.makedirs(parent, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=parent) as t:
        new = os.path.join(t, 'o')
        if not get('guest-obj', k, {'o': new}) or not _for_system(new, _cc1(_driver_of(cc, env))[1]): return False
        os.replace(new, obj)
    return True

def _guest_input(cc, src, more, env, later=False):
    """compiler_input, without running the preprocessor when what it read the last time is the same, and _same_input.
    later: '' in place of the second, if it was not remembered with the first and the preprocessor would have to run for it"""
    driver = _driver_of(cc, env)
    if driver is None: return None, None
    seen = key('seen 1', driver, *cc, src, ('file', src), *more)
    with tempfile.TemporaryDirectory() as t:
        note = os.path.join(t, 'note')
        if get('guest-seen', seen, {'note': note}):
            try:
                with open(note, 'rb') as f: was = json.loads(zlib.decompress(f.read()))
                if all(file_hash(p) == h for p, h in was['files'].items()) and _places(was['names'], was['dirs']) == was['places']:
                    if 'same' in was or later: return was['key'], was.get('same', '')
                    got = _preprocessed(cc, src, more, env)          # remembered before there was a second key
                    same = _same_input(driver, src, got[1], more) if got and got[0] == was['key'] else None
                    _remember(seen, dict(was, same=same), note)
                    return was['key'], same
            except (OSError, ValueError, KeyError, TypeError, AttributeError, zlib.error): pass
        began = time.time_ns()
        got = _preprocessed(cc, src, more, env)
        if not got: return None, None
        same = _same_input(driver, src, got[1], more)
        was = _what_it_read(driver, src, got[1], began)
        if was: _remember(seen, dict(was, key=got[0], same=same), note)
        return got[0], same

def _remember(seen, was, note):
    with open(note + '.new', 'wb') as f: f.write(zlib.compress(json.dumps(was).encode(), 1))
    put('guest-seen', seen, {'note': note + '.new'})

def _after():
    """what else a kept object depends on: the step after the compiler"""
    import sign_masks
    return (('file', sign_masks.__file__),)

def compile_guest(cc, src, obj, env=None, wider=None):
    """compiles one C file of a translated program (tools/sign_masks.py), or takes the object of an earlier build that was
    made from exactly the same. For the Mac and for iOS alike: a change of what may be reused belongs here, not in a builder.
    wider: a key for a file whose text does not show all it uses. Returns the CompletedProcess"""
    import sign_masks
    k, same = _guest_input(cc, src, _after(), env, later=True) if root() else (None, None)
    k = k or (wider if root() else None)
    reused = bool(k) and get('guest-obj', k, {'o': obj})
    if not reused:
        if same == '': k, same = _guest_input(cc, src, _after(), env)
        reused = 'shared' if same and _from_other(cc, same, obj, env) else False
    if reused:
        if same and reused is True and not has('guest-obj', _named(same)): _name(same, k)
        result = subprocess.CompletedProcess(cc, 0, '', '')
        result.reused = reused
        return result
    r = sign_masks.compile(cc, src, obj, env=env)
    if k and r.returncode == 0:
        put('guest-obj', k, {'o': obj})
        if same: _name(same, k)
    return r

def ready(cc, src, env=None):
    """whether compile_guest would find this part"""
    k, same = _guest_input(cc, src, _after(), env) if root() else (None, None)
    return has('guest-obj', k) or has('guest-obj', _named(same))

def unnamed():
    """The parts of builds from before _same_input that are still kept, as [(entry, its C file, the files it read)]. A part
    whose C file is gone or has changed since is left out: what it was made from cannot be checked any more"""
    r, found = root(), []
    folder = os.path.join(r or '', 'guest-seen')
    for seen in os.listdir(folder) if r and os.path.isdir(folder) else ():
        try:
            with open(os.path.join(folder, seen, 'note'), 'rb') as f: was = json.loads(zlib.decompress(f.read()))
            if 'same' in was or not has('guest-obj', was['key']): continue
            src, = [p for p in was['files'] if p.endswith('.c')]
            if os.path.isfile(src): found.append((seen, src, was['files']))
        except (OSError, ValueError, KeyError, TypeError, AttributeError, zlib.error): pass
    return found

def name_earlier(seen, src, commands, env=None, folders=()):
    """Makes one of those parts known to other builds. commands: how it can have been compiled, folders: where that build can
    have been started, besides /. Its entry's name is a hash of the command, the compiler and the C file, so only the right one
    is taken, and the text has to give the object's key again"""
    with tempfile.TemporaryDirectory() as t:
        note, same = os.path.join(t, 'note'), None
        if not get('guest-seen', seen, {'note': note}): return False
        with open(note, 'rb') as f: was = json.loads(zlib.decompress(f.read()))
        for cc, began in ((cc, began) for cc in commands for began in dict.fromkeys(('/', *folders))):
            driver = _driver_of(cc, env, began)
            if driver is None or key('seen 1', driver, *cc, src, ('file', src), *_after()) != seen: continue
            got = _preprocessed(cc, src, _after(), env, began)
            if got and got[0] == was['key'] and has('guest-obj', got[0]): same = _same_input(driver, src, got[1], _after())
            break
        if same and not has('guest-obj', _named(same)): _name(same, was['key'])
        _remember(seen, dict(was, same=same), note)          # also without one, so this is not looked at again
        return bool(same)

class BuildStats:
    """The parent collects worker results. Count translated C only, excluding runtime and assembly."""
    def __init__(self):
        self.start = time.monotonic()
        self.output = None
        self.counts = dict(modules_checked=0, modules_reused=0, modules_translated=0,
                           c_reused=0, c_compiled=0, c_shared=0)
        self.seconds = dict(translate=0., compile=0., app=0.)

    def module(self, message):
        reused = 'reused translation' in message or 'up to date' in message
        self.counts['modules_checked'] += 1
        self.counts['modules_reused' if reused else 'modules_translated'] += 1

    def part(self, reused):
        self.counts['c_reused' if reused else 'c_compiled'] += 1
        self.counts['c_shared'] += reused == 'shared'

    def elapsed(self, stage, since):
        self.seconds[stage] += time.monotonic() - since

    def report(self):
        if not self.output or not self.counts['modules_checked']: return
        self.seconds['total'] = time.monotonic() - self.start
        data = dict(self.counts, seconds={k: round(v, 3) for k, v in self.seconds.items()})
        print('Modules checked: {modules_checked}, reused: {modules_reused}, translated: {modules_translated}. '
              'Translated C files reused: {c_reused} ({c_shared} from a build for another system or folder), compiled: {c_compiled}.'.format(**data), flush=True)
        print('@CACHE ' + json.dumps(data), flush=True)
        path = os.path.join(self.output, 'build-stats.json')
        with open(path + '.new', 'w') as f:
            json.dump(data, f, indent=2)
        os.replace(path + '.new', path)


stats = BuildStats()


@contextmanager
def _lock(folder, exclusive=False):
    # Readers and writers preparing files can run together. Publication and
    # eviction are exclusive, including across unrelated builder processes.
    os.makedirs(folder, exist_ok=True)
    with open(os.path.join(folder, '.lock'), 'ab') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX if exclusive else fcntl.LOCK_SH)
        yield


_SESSION = 'DAISY_BUILD_SESSION'


def _pin(r, kind, k):
    # One append per entry. Spawned workers inherit the build's journal name.
    name = os.environ.get(_SESSION)
    if name and os.path.dirname(name) == r:
        with open(name, 'ab', buffering=0) as f:
            f.write(f'{kind}/{k}\n'.encode())


@contextmanager
def session():
    """Pin hits and writes until this builder finishes. A killed builder drops
    its journal lock automatically. Another builder then reclaims the journal."""
    r = root()
    previous = os.environ.get(_SESSION)
    if not r or (previous and os.path.dirname(previous) == r and os.path.isfile(previous)):
        yield
        return
    try:
        with _lock(r, True):
            journal = tempfile.NamedTemporaryFile(prefix='.active-', dir=r, delete=False)
            fcntl.flock(journal, fcntl.LOCK_EX)
    except OSError as e:
        print(f'buildcache: disabled ({e})', file=sys.stderr)
        old = os.environ.get('DAISY_BUILD_CACHE')
        os.environ['DAISY_BUILD_CACHE'] = 'off'
        try:
            yield
        finally:
            if old is None: os.environ.pop('DAISY_BUILD_CACHE', None)
            else: os.environ['DAISY_BUILD_CACHE'] = old
        return
    os.environ[_SESSION] = journal.name
    try:
        yield
    finally:
        if previous: os.environ[_SESSION] = previous
        else: os.environ.pop(_SESSION, None)
        try:
            with _lock(r, True):
                # Include this build in the protected set until pruning finishes.
                _prune(r)
                os.unlink(journal.name)
        except OSError as e:
            print(f'buildcache: could not prune ({e})', file=sys.stderr)
        finally:
            journal.close()


def _copy(src, dst):
    # clonefile makes independent files even on a later write. Never hard link.
    if _clone and _clone(os.fsencode(src), os.fsencode(dst), 0) == 0:
        return
    shutil.copyfile(src, dst)


def _compressed(kind, name):
    return kind in ('lift32', 'lift64') and name.endswith(('.c', '.h'))


def get(kind, k, files):
    """Verify all members before installing any of them."""
    r = root()
    if not r: return False
    d = os.path.join(r, kind, k)
    try:
        with _lock(r), ExitStack() as stack:
            if not os.path.isdir(d): return False
            try:
                with open(os.path.join(d, '.sums')) as f:
                    sums = dict(l.rstrip('\n').split(' ', 1)[::-1] for l in f)
            except FileNotFoundError:
                if kind in ('lift32', 'lift64'): return False
                sums = None
            tmp = {}
            for n, dst in files.items():
                parent = os.path.dirname(os.path.abspath(dst))
                os.makedirs(parent, exist_ok=True)
                t = os.path.join(stack.enter_context(tempfile.TemporaryDirectory(dir=parent)), 'file')
                src = os.path.join(d, n)
                if _compressed(kind, n) and os.path.isfile(src + '.gz'):
                    with gzip.open(src + '.gz', 'rb') as a, open(t, 'wb') as b:
                        shutil.copyfileobj(a, b, 1 << 20)
                else:
                    _copy(src, t)
                if sums is not None and sums.get(n) != content_hash(t): return False
                # clonefile preserves the source mtime. Progress and rebuild_ios
                # need the time this verified output became part of this build.
                os.utime(t)
                tmp[n] = t
            _pin(r, kind, k)
            os.utime(d)
            for n, t in tmp.items(): os.replace(t, files[n])
            return True
    except (OSError, ValueError, EOFError, zlib.error):
        return False


def put(kind, k, files):
    r = root()
    if not r: return
    parent = os.path.join(r, kind)
    d = os.path.join(parent, k)
    try:
        with ExitStack() as stack:
            with _lock(r):
                os.makedirs(parent, exist_ok=True)
                t = stack.enter_context(tempfile.TemporaryDirectory(prefix='.put-', dir=parent))
                writing = stack.enter_context(open(os.path.join(t, '.writing'), 'wb'))
                fcntl.flock(writing, fcntl.LOCK_EX)
            with open(os.path.join(t, '.sums'), 'w') as sums:
                for n, src in files.items():
                    dst = os.path.join(t, n)
                    if _compressed(kind, n):
                        with open(src, 'rb') as a, gzip.open(dst + '.gz', 'wb', compresslevel=1) as b:
                            shutil.copyfileobj(a, b, 1 << 20)
                    else:
                        _copy(src, dst)
                    sums.write(f'{content_hash(src)} {n}\n')
            with _lock(r, True):
                os.unlink(writing.name)
                _pin(r, kind, k)
                if os.path.isdir(d): shutil.rmtree(d)
                os.replace(t, d)
                if os.path.dirname(os.environ.get(_SESSION, '')) != r: _prune(r)
    except OSError as e:
        print(f'buildcache: not kept ({e})', file=sys.stderr)


def _active(path):
    try:
        with open(path, 'rb') as f:
            fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        return True
    except FileNotFoundError:
        pass
    return False


def prune(r):
    with _lock(r, True):
        _prune(r)


def _prune(r):
    cap = float(os.environ.get('DAISY_BUILD_CACHE_GB') or 12) * (1 << 30)
    protected = set()
    for name in os.listdir(r):
        if name.startswith('.active-'):
            path = os.path.join(r, name)
            if _active(path):
                with open(path) as f: protected.update(f.read().splitlines())
            else:
                os.unlink(path)
    total, candidates = 0, []
    for kind in os.listdir(r):
        kd = os.path.join(r, kind)
        if not os.path.isdir(kd): continue
        for k in os.listdir(kd):
            d = os.path.join(kd, k)
            if not os.path.isdir(d): continue
            if k.startswith('.put-'):
                if not _active(os.path.join(d, '.writing')): shutil.rmtree(d, ignore_errors=True)
                continue
            size = sum(os.path.getsize(os.path.join(dp, n)) for dp, _, fn in os.walk(d) for n in fn)
            total += size
            if f'{kind}/{k}' not in protected:
                candidates.append((os.stat(d).st_mtime, size, d))
    for _, size, d in sorted(candidates):
        if total <= cap: break
        shutil.rmtree(d)
        total -= size
    if total > cap:
        print(f'buildcache: active builds need {total / (1 << 30):.2f} GiB, above the {cap / (1 << 30):g} GiB limit', file=sys.stderr)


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
