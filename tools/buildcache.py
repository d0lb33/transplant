"""buildcache.py: the outputs of DAISY's slow build steps (NativeAOT's ilc for a .NET program, the lift and the C
compile of an Intel Mac program), kept by the hash of everything they were made from, so a conversion run again after
a change to DAISY's own runtime reuses them and only compiles and links what changed (minutes, not the half hour of a
whole compile). A step whose inputs changed in any byte has another key and is made again.

  DAISY_BUILD_CACHE=<folder>   where (default: Cache/build in the shared folder, tools/places.py); "off": nothing kept or reused
  DAISY_BUILD_CACHE_GB=<n>     how much it should hold (default: places.cache_limit). Over it, a build says so and deletes nothing
  buildcache.py --selftest"""
import sys; sys.dont_write_bytecode = True
import ctypes, fcntl, gzip, hashlib, json, time, os, re, shlex, shutil, subprocess, tempfile, zlib
from contextlib import contextmanager, ExitStack
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import places

# macOS' /usr/bin/python3 sets these for what it starts, also for an app that it opens. Then a compiler looks for headers and
# libraries of this Mac in /usr/local too, also in a build for an iPhone, and nothing that was kept without them would fit
for _n in ('CPATH', 'C_INCLUDE_PATH', 'CPLUS_INCLUDE_PATH', 'OBJC_INCLUDE_PATH', 'OBJCPLUS_INCLUDE_PATH', 'LIBRARY_PATH'): os.environ.pop(_n, None)

_clone = getattr(ctypes.CDLL(None), 'clonefile', None)

def root():
    r = os.environ.get('DAISY_BUILD_CACHE') or places.cache('build')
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
def _driver_of(cc, env):
    """what the compiler's driver passes on for these options, with its version, or None. It also names the folder that the
    build was started in, for debugging data. A part without such data is the same from anywhere, so / stands there: the
    Transplant app starts a build in /, and one from a terminal finds the same parts"""
    d = (*cc, (env or os.environ).get('DEVELOPER_DIR'))
    if d not in _driver:
        r = subprocess.run([*cc, '-###', '-c', '-x', 'c', '/dev/null', '-o', '/dev/null'], capture_output=True, env=env)
        _driver[d] = r.stdout + r.stderr if not r.returncode and b' version ' in r.stderr else None
    said = _driver[d]
    if said is None or b'"-debug-info-kind' in said: return said
    return _BEGAN.sub(rb'\1/', said)

def _preprocessed(cc, src, more, env):
    """(the key of compiler_input, the text it was made from), or None"""
    driver = _driver_of(cc, env)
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

def _guest_input(cc, src, more, env):
    """compiler_input, without running the preprocessor when what it read the last time is the same, and _same_input"""
    driver = _driver_of(cc, env)
    if driver is None: return None, None
    seen = key('seen 1', driver, *cc, src, ('file', src), *more)
    with tempfile.TemporaryDirectory() as t:
        note = os.path.join(t, 'note')
        if get('guest-seen', seen, {'note': note}):
            try:
                with open(note, 'rb') as f: was = json.loads(zlib.decompress(f.read()))
                if all(file_hash(p) == h for p, h in was['files'].items()) and _places(was['names'], was['dirs']) == was['places']:
                    return was['key'], was['same']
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
    import guest_parts, sign_masks
    return (('file', sign_masks.__file__), ('file', guest_parts.__file__))

# How translated code is linked. With -O the linker keeps one of all functions that are the same. In a large game that one
# is out of reach of a jump for most who use it, and they get there through several others (up to eight in Satisfactory,
# whose returns once went through such a function). Merging saves 54 KB of its 1 GB
LINK_GUEST = ('-Wl,-no_deduplicate',)
# How it is compiled, for every system. The threshold is how large a part the compiler copies to go on where a check has
# already been made: its usual 6 is too small for the checks of an address, so each field of a structure was checked again.
# The second keeps it from using the stack below its pointer, where a call of the program puts two addresses (pinned.h, A64_BL)
GUEST_CC = ('-mllvm', '-jump-threading-threshold=20', '-mno-red-zone')

def compile_guest(cc, src, obj, env=None, wider=None):
    """compiles one C file of a translated program (tools/sign_masks.py), or takes the object of an earlier build that was
    made from exactly the same. For the Mac and for iOS alike: a change of what may be reused belongs here, not in a builder.
    wider: a key for a file whose text does not show all it uses. Returns the CompletedProcess"""
    import guest_slices
    cc = [*cc, *GUEST_CC]
    k, same = _guest_input(cc, src, _after(), env) if root() else (None, None)
    k = k or (wider if root() else None)
    reused = bool(k) and get('guest-obj', k, {'o': obj})
    if not reused:
        reused = 'shared' if same and _from_other(cc, same, obj, env) else False
    if reused:
        if same and reused is True and not has('guest-obj', _named(same)): _name(same, k)
        _pin_parts(k if reused is True else _named(same))
        result = subprocess.CompletedProcess(cc, 0, '', '')
        result.reused = reused
        return result
    r = guest_slices.compile(cc, src, obj, env=env)
    if k and r.returncode == 0:
        with tempfile.TemporaryDirectory() as t:
            own = {}
            if getattr(r, 'parts', None):               # its functions, which the next version of this file needs
                own['p'] = os.path.join(t, 'p')
                with open(own['p'], 'w') as f: f.write(r.parts)
            put('guest-obj', k, {'o': obj, **own})
        if same: _name(same, k)
    return r

def _pin_parts(k):
    """an object that is reused keeps the functions it was made from, though nothing reads them now"""
    r = root()
    try:
        with open(os.path.join(r, 'guest-obj', k, 'p')) as f: parts = f.read()
        os.utime(os.path.join(r, 'guest-parts', parts))
        _pin(r, 'guest-parts', parts)
    except (OSError, TypeError): pass

def ready(cc, src, env=None):
    """whether compile_guest would find this part"""
    k, same = _guest_input([*cc, *GUEST_CC], src, _after(), env) if root() else (None, None)
    return has('guest-obj', k) or has('guest-obj', _named(same))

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
# A file that lists the entries one build of a game used (tools/pieces.py). While the game is in the library they do not
# count as old (delete). A build writes <file>.new and puts it in place when it is finished; until then both count.
PIECES = 'DAISY_BUILD_PIECES'


def _lines(path):
    try:
        with open(path) as f: return f.read().splitlines()
    except OSError: return []


@contextmanager
def _listing():
    path = os.environ.get(PIECES)
    if not path:
        yield
        return
    new = path + '.new'
    os.makedirs(os.path.dirname(path), exist_ok=True)
    if stopped := _lines(new):                      # what a build that was stopped had made is of use to this one
        with open(path, 'a') as f: f.write('\n'.join(stopped) + '\n')
    open(new, 'w').close()
    yield
    now = set(_lines(new))                          # not after an error: then both stay
    for whole in [n for n in now if n.startswith(KEEP)]:
        now.remove(whole)
        kind = whole[len(KEEP):]
        now.update(l for l in _lines(path) + _lines(path + '.old') if kind == '*' or l.startswith(kind + '/'))
    with open(new, 'w') as f: f.write(''.join(f'{l}\n' for l in sorted(now)))
    os.replace(new, path)


KEEP = 'keep '


def still_used(kind='*', k=None):
    """A builder found its last result in the project and did not ask the cache: what it used stays on the game's list."""
    if not root(): return
    if k and has(kind, k): _pin(root(), kind, k)
    else: _pin(root(), f'{KEEP}{kind}', None)


def _pin(r, kind, k):
    # One append per entry. Spawned workers inherit the build's journal name.
    name = os.environ.get(_SESSION)
    if name and os.path.dirname(name) == r:
        line = (f'{kind}/{k}\n' if k else f'{kind}\n').encode()
        for path in (name, os.environ.get(PIECES)):
            if not path: continue
            try:
                with open(path if path == name else path + '.new', 'ab', buffering=0) as f: f.write(line)
            except OSError:
                if path == name: raise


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
        with _listing():
            yield
    finally:
        if previous: os.environ[_SESSION] = previous
        else: os.environ.pop(_SESSION, None)
        try:
            with _lock(r, True):
                _tidy(r)
                os.unlink(journal.name)
            _told(r)
        except OSError as e:
            print(f'buildcache: could not tidy ({e})', file=sys.stderr)
        finally:
            journal.close()


def _copy(src, dst):
    # clonefile makes independent files even on a later write. Never hard link.
    if _clone and _clone(os.fsencode(src), os.fsencode(dst), 0) == 0:
        return
    shutil.copyfile(src, dst)


def _compressed(kind, name):
    """What is kept with gzip. Objects take 28% of their size so, at 180 MB/s, and are back at 500 MB/s."""
    return (kind in ('lift32', 'lift64') and name.endswith(('.c', '.h')) or (kind, name) in (('guest-obj', 'o'), ('lift64', 'image'))
            or kind in ('unity-arm64', 'macarm64-obj'))


def get(kind, k, files):
    """Verify all members before installing any of them."""
    r = root()
    if not r: return False
    d = os.path.join(r, kind, k)
    try:
        with _lock(r), ExitStack() as stack:
            if not os.path.isdir(d): return False
            with open(os.path.join(d, '.sums')) as f:
                sums = dict(l.rstrip('\n').split(' ', 1)[::-1] for l in f)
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
                if sums.get(n) != content_hash(t): return False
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


_full = False
def _room(r):
    """Whether the disk has room for more. Else the build goes on, and what it makes is not kept."""
    global _full
    try:
        if shutil.disk_usage(os.path.dirname(r) if not os.path.isdir(r) else r).free >= SPARE: return True
    except OSError: return True
    if not _full: print('buildcache: the disk is almost full, so new pieces are not kept for the next build', file=sys.stderr)
    _full = True
    return False


def put(kind, k, files):
    r = root()
    if not r: return
    if not _room(r): return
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
                if os.path.dirname(os.environ.get(_SESSION, '')) != r: _tidy(r)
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


def _of_games(but=None):
    """the entries that the builds of the games in the library used. but: leaves out the lists in this folder"""
    import pieces
    return {l for p in pieces.lists() if p.parent != but for l in _lines(p)}


SPARE = 5 * places.GB         # with less than this free on the disk, a build keeps nothing more


def _tidy(r):
    """Clears up after builders that were killed. The entries that are in use now are the answer. No entry goes here: nothing
    leaves the cache unless the person says so (delete)."""
    used = set()
    for name in os.listdir(r):
        path = os.path.join(r, name)
        if name.startswith('.active-'):
            if _active(path): used.update(_lines(path))
            else: os.unlink(path)
        elif os.path.isdir(path):
            for k in os.listdir(path):
                if k.startswith('.put-') and not _active(os.path.join(path, k, '.writing')):
                    shutil.rmtree(os.path.join(path, k), ignore_errors=True)
    return used


def _entries(r):
    """(its name, its size, its folder) of each"""
    for kind in os.listdir(r):
        kd = os.path.join(r, kind)
        for k in os.listdir(kd) if os.path.isdir(kd) else ():
            d = os.path.join(kd, k)
            if os.path.isdir(d) and not k.startswith('.put-'):
                yield f'{kind}/{k}', sum(os.path.getsize(os.path.join(dp, n)) for dp, _, fn in os.walk(d) for n in fn), d


def delete(game=None):
    """Removes what no game in the library lists, or what only this game does (the folder of its lists). A build in progress
    keeps what it uses. Returns how many bytes went."""
    r, gone = root(), 0
    if not r or not os.path.isdir(r): return 0
    with _lock(r, True):
        used, others = _tidy(r), _of_games(game)
        mine = {l for p in sorted(game.glob('*.txt*')) for l in _lines(p)} if game else None
        for name, size, d in list(_entries(r)):
            if name in used or name in others or mine is not None and name not in mine: continue
            shutil.rmtree(d)
            gone += size
    return gone


def _told(r):
    """After a build: whether the cache is over its limit"""
    cap, total = places.cache_limit(r), sum(size for _, size, _ in _entries(r))
    if total > cap:
        print(f'buildcache: the build cache has {total / places.GB:.1f} GB, above its limit of {cap / places.GB:g} GB. Nothing was deleted. '
              'Raise the limit on the Storage page of the Transplant app, or delete what no game uses: tools/port_setup.py cache --delete old', file=sys.stderr)


def selftest():
    fails = 0
    def arm(name, ok, got):
        nonlocal fails; fails += not ok; print(f'{"ok  " if ok else "FAIL"} {name}: {got}')
    with tempfile.TemporaryDirectory(prefix='buildcache-selftest.') as t:
        os.environ['DAISY_BUILD_CACHE'] = os.path.join(t, 'c'); os.environ['DAISY_BUILD_CACHE_GB'] = str(100 / places.GB)   # room for one 3-byte entry and its sum
        a = os.path.join(t, 'a.o'); open(a, 'wb').write(b'one')
        k1 = key('ilc', ('file', a)); put('x', k1, {'a.o': a})
        out = os.path.join(t, 'out', 'a.o')
        arm('a kept output comes back for the same inputs', get('x', k1, {'a.o': out}) and open(out, 'rb').read() == b'one', open(out, 'rb').read() if os.path.exists(out) else None)
        open(a, 'wb').write(b'two')
        k2 = key('ilc', ('file', a))
        arm('one changed byte of an input is another key: nothing reused', k2 != k1 and not get('x', k2, {'a.o': out}), (k1[:8], k2[:8]))
        put('x', k2, {'a.o': a})
        arm('over its size nothing goes by itself', os.path.isdir(os.path.join(t, 'c', 'x', k1)), sorted(os.listdir(os.path.join(t, 'c', 'x'))))
        delete(); arm('what no game uses goes when asked', not os.listdir(os.path.join(t, 'c', 'x')), os.listdir(os.path.join(t, 'c', 'x')))
        put('x', k2, {'a.o': a})
        os.environ['DAISY_BUILD_CACHE'] = 'off'
        arm('DAISY_BUILD_CACHE=off reuses nothing', not get('x', k2, {'a.o': out}), 'off')
    print(f'buildcache selftest: {fails} failed'); return 1 if fails else 0

if __name__ == '__main__':
    sys.exit(selftest() if sys.argv[1:] == ['--selftest'] else (print(__doc__) or 2))
