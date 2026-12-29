# Rewrite a program's PE modules and link them with the runtime into one native macOS executable.
#   build.py <gamedir> <outdir> <exe> <dll> ...
#   build.py <gamecopy> <outdir> <exe> --auto --d3d8to9 <bridge.dll> --arch arm64
#   build.py <gamedir> <outdir> <plugin.dll> --auto --plugin   a VST 2 plug-in DLL: the helper a converted plug-in's
#                                                              shim starts (runtime/plughost.c), with the window layer
import os, re, subprocess, sys
from concurrent.futures import ProcessPoolExecutor
HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CC = ['clang', '-target', 'x86_64-apple-macos13']
CC_A64 = ['clang', '-target', 'arm64-apple-macos13']
sys.path.insert(0, os.path.join(HERE, 'tools'))

import build_jobs, buildcache, functools, steam_sdk, struct, lift_cache, time


@functools.lru_cache(maxsize=8)
def lib_index(gamedir, near=None):
    """the program's libraries by file name: its own folder first, then folders below it (a Source engine game keeps
    launcher.dll, engine.dll and the rest in bin\\ and its game code in <mod>\\bin\\, and loads them by path; the
    runtime finds a converted library by its file name). The nearest copy of a name wins, but one in the
    folder `near` goes before: a game and its launcher in different folders each have their own (tools/build_ios.py)."""
    idx = {}
    for root, dirs, files in os.walk(gamedir):
        depth = os.path.relpath(root, gamedir).count(os.sep) + (root != gamedir)
        if depth >= 3: dirs[:] = []; continue
        dirs[:] = sorted(d for d in dirs if d.lower() not in ('x64', 'linux64', 'osx64', '_commonredist', 'redist', 'sdk'))
        for f in sorted(files):
            if f.lower().endswith(('.dll', '.exe', '.mfx', '.asi')) and (f.lower() not in idx or idx[f.lower()][0] > depth):
                idx[f.lower()] = (depth, os.path.join(root, f))
    out = {k: v[1] for k, v in idx.items()}
    if near:
        out.update({f.lower(): os.path.join(near, f) for f in sorted(os.listdir(near))
                    if f.lower().endswith(('.dll', '.exe', '.mfx', '.asi')) and os.path.isfile(os.path.join(near, f))})
    return out


def find(gamedir, name, near=None):
    p = lib_index(gamedir, near).get(name.lower())
    if p: return p
    raise SystemExit(f'{name} not in {gamedir}')

def prefix(name): return 'm_' + re.sub(r'[^a-z0-9]', '_', name.lower())

def objpath(job):
    """the object a module job produces: <out>.o for x86-64, <out>.a64.o for arm64"""
    return job[3] + ('.a64.o' if len(job) > 4 and job[4] == 'arm64' else '.o')

def guest_cc(folder):
    return CC_A64 + ['-O2', '-w', '-fno-strict-aliasing', '-I', os.path.join(HERE, 'runtime', 'arm64'),
                     '-I', os.path.join(HERE, 'runtime'), '-I', folder]


def lift_a64(job):
    """(job, C files to compile or None, message, how many there are): the same translation as the iOS builder"""
    path, pfx, base, out = job[:4]
    d = out + '.a64'
    return job, *lift_cache.lift32(path, pfx, base, d, d + '.o', d + '.base', guest_cc(d), None)


def compile_a64(c):
    k = buildcache.compile_guest(guest_cc(os.path.dirname(c)), c, c[:-2] + '.o')
    return c, k.returncode, k.stderr[-3000:], getattr(k, 'reused', False)


def combine_a64(job, cs):
    """one object of a module's parts; what went wrong, or None"""
    path, pfx, base, out = job[:4]
    d = out + '.a64'
    k = subprocess.run(CC_A64 + ['-r', '-nostdlib', '-o', d + '.o'] + [c[:-2] + '.o' for c in cs], capture_output=True, text=True)
    if k.returncode:
        return f'COMBINE FAILED {path}\n{k.stderr[-3000:]}'
    with open(d + '.base', 'w') as f:
        f.write(hex(base) + os.environ.get('DAISY_A64_ORDER', ''))
    lift_cache.combined32(path, pfx, base, d, d + '.o', guest_cc(d), None, len(cs))


def all_a64(jobs, most=None, progress=lambda part: None):
    """Translate every module, then compile the parts of all of them in one pool, as tools/build_ios.py does. A pool for each
    module inside a pool of modules started many times more compilers than the Mac has cores or memory for. A module that
    failed has no object afterwards. most: the modules that fit in memory at once. progress is told how much is done."""
    stats, to_compile = buildcache.stats, []
    size = {j: os.path.getsize(j[0]) for j in jobs}
    whole, done = sum(size.values()) or 1, 0
    started = time.monotonic()
    with ProcessPoolExecutor(build_jobs.start('translate', len(jobs), 'macosx', most)) as ex:
        for job, cs, msg, count in ex.map(lift_a64, jobs):
            print(msg, flush=True)
            stats.module(msg)
            if cs is None: stats.counts['c_reused'] += count
            else: to_compile.append((job, cs))
            done += size[job]; progress(done / whole / 2)
    stats.elapsed('translate', started)
    started = time.monotonic()
    owner = {c: job for job, cs in to_compile for c in cs}
    failed = set()
    with ProcessPoolExecutor(build_jobs.start('compile', len(owner), 'macosx')) as ex:
        for n, (c, rc, err, reused) in enumerate(ex.map(compile_a64, owner), 1):
            stats.part(reused)
            if rc and owner[c] not in failed:
                failed.add(owner[c])
                print(f'COMPILE FAILED {c}\n{err}', flush=True)
            progress(0.5 + n / len(owner) / 2)
    for job, cs in to_compile:
        if job not in failed and (bad := combine_a64(job, cs)): print(bad, flush=True)
    stats.elapsed('compile', started)
    progress(1)


def one(job):
    path, pfx, base, out = job[:4]
    s = out + '.s'
    rw = os.path.join(HERE, 'pe2mac', 'rewrite.py')
    if os.path.exists(out + '.o') and os.path.exists(out + '.base') and open(out + '.base').read() == hex(base) + os.environ.get('DAISY_ORIGINAL_CODE_PTRS', '') \
            and os.path.getmtime(out + '.o') > max(os.path.getmtime(rw), os.path.getmtime(path)):
        return f'{os.path.basename(path)}: up to date'
    r = subprocess.run([sys.executable, '-I', '-B', os.path.join(HERE, 'pe2mac', 'rewrite.py'), path, pfx, s, '--base', hex(base)],
                       capture_output=True, text=True)
    if r.returncode:
        if os.path.exists(out + '.o'): os.remove(out + '.o')   # a stale object from an older rewrite must not be linked
        return f'REWRITE FAILED {path}\n{r.stderr}'
    c = subprocess.run(CC + ['-c', s, '-o', out + '.o'], capture_output=True, text=True)
    if c.returncode:
        if os.path.exists(out + '.o'): os.remove(out + '.o')
        return f'ASSEMBLE FAILED {path}\n{c.stderr[:3000]}'
    open(out + '.base', 'w').write(hex(base) + os.environ.get('DAISY_ORIGINAL_CODE_PTRS', ''))
    return r.stdout.strip()

@functools.lru_cache(maxsize=None)
def imports_of(path, _changed):
    """((library, its functions), ...) of a 32-bit module. A function that is asked for by number is '#1'."""
    found = []
    try:
        with open(path, "rb") as f:
            b = f.read()
        pe = struct.unpack_from("<I", b, 0x3C)[0]
        count, optional = struct.unpack_from("<H", b, pe + 6)[0], struct.unpack_from("<H", b, pe + 20)[0]
        if b[:2] != b"MZ" or struct.unpack_from("<H", b, pe + 4)[0] != 0x14C:
            return ()
        sections = [struct.unpack_from("<4I", b, pe + 24 + optional + 40 * i + 8) for i in range(count)]

        def off(rva):
            return next(rva - va + raw for size, va, held, raw in sections if va <= rva < va + max(size, held))
        row = struct.unpack_from("<I", b, pe + 24 + 104)[0]
        while row:
            name = struct.unpack_from("<I", b, off(row) + 12)[0]
            if not name:
                break
            functions, table = [], struct.unpack_from("<I", b, off(row))[0] or struct.unpack_from("<I", b, off(row) + 16)[0]
            try:
                at = off(table) if table else len(b)
                while at + 4 <= len(b) and (entry := struct.unpack_from("<I", b, at)[0]):
                    text = 0 if entry >> 31 else off(entry) + 2
                    functions.append(b[text:b.index(b"\0", text)].decode("latin1") if text else f"#{entry & 0xFFFF}")
                    at += 4
            except (ValueError, StopIteration):      # a packed module may have no names: its libraries still count
                pass
            at, row = off(name), row + 20
            found.append((b[at:b.index(b"\0", at)].decode("latin1").lower(), tuple(functions)))
    except (OSError, ValueError, struct.error, StopIteration):
        pass
    return tuple(found)


def imported_libraries(path):
    """The libraries that a 32-bit module asks for when it starts. Reads only the import table: a whole PE with its relocations
    takes seconds for a large module, and auto_modules asks again and again."""
    return [name for name, _ in imports_of(str(path), os.stat(path).st_mtime_ns)]


def imported_functions(path):
    """{library: the functions that a 32-bit module asks it for when it starts}."""
    found = {}
    for name, functions in imports_of(str(path), os.stat(path).st_mtime_ns):
        found.setdefault(name, []).extend(functions)
    return found


def auto_modules(gamedir, exe, near=None, beside=True):
    """The program's own libraries: those its modules import, and those named in a module's bytes (loaded by name while
    running). Returns (needed, optional): a library that is only named may fail to rewrite without stopping the build.
    beside: also those that only lie beside one of them, or fit a plug-in. A launcher next to a game would get all of it."""
    import struct
    # .mfx = a Clickteam Fusion extension, a DLL by another name (tools/clickteam.py takes them out of the program)
    idx = lib_index(gamedir, near)
    try: packed = [l.strip().lower() for l in open(os.path.join(gamedir, '.daisy-packed')) if l.strip()]
    except OSError: packed = []
    def is32(p):
        b = open(p, 'rb').read(4096)
        try: return b[:2] == b'MZ' and struct.unpack_from('<H', b, struct.unpack_from('<I', b, 0x3c)[0] + 4)[0] == 0x14c
        except struct.error: return False
    imports = imported_libraries
    need, opt, q = [], [], [exe.lower()]; seen = set(q) | {'steamclient.dll', 'steamclient64.dll'}   # Steam's client is the bridge (steam32.c), never the game's copy
    while q:
        k = q.pop(0); raw = open(idx[k], 'rb').read().lower()
        for d in imports(idx[k]):
            if d in idx and d not in seen and d != 'dbghelp.dll' and is32(idx[d]): seen.add(d); need.append(d); q.append(d)
        for d in sorted(idx):
            if d.endswith('.dll') and d not in seen and d != 'dbghelp.dll' and is32(idx[d]) and (d.encode() in raw or d.encode('utf-16le') in raw or d[:-4].encode() + b'\0' in raw):
                seen.add(d); opt.append(d); q.append(d)
    for d in packed:     # loaded by a path the program makes while running: named nowhere in its bytes
        if d in idx and d not in seen and d.endswith(('.dll', '.mfx')) and is32(idx[d]): seen.add(d); opt.append(d)
    if not beside: return need, opt
    # a library beside one the program uses is converted too: engines build plug-in names while running
    # ("stdshader_" + the Direct3D level), so Alien Swarm never found stdshader_dx9.dll and drew nothing
    dirs = {os.path.dirname(idx[k]) for k in seen if k in idx}
    for d in sorted(idx):
        if d.endswith('.dll') and d not in seen and d != 'dbghelp.dll' and os.path.dirname(idx[d]) in dirs and is32(idx[d]):
            seen.add(d); opt.append(d)
    # The Miles sound system scans its folder for *.asi: DLLs that decode MP3 and speech, by another name
    if any(b'.asi' in open(idx[k], 'rb').read().lower() for k in seen if k in idx):
        for d in sorted(idx):
            if d.endswith('.asi') and d not in seen and os.path.dirname(idx[d]) in dirs and is32(idx[d]): seen.add(d); opt.append(d)
    # A plug-in links against the program's own library and is found by scanning a folder while running (VLC:
    # 365 plugins\<kind>\lib*_plugin.dll import libvlccore.dll; none was converted and VLC said "no plugins were
    # found"). A library importing one the program uses is converted with its own imports. Runtime libraries
    # (C runtime, compiler support) do not count: every DLL in the folder imports those.
    def ownlib(k):
        return not (k.startswith(('msvc', 'vcruntime', 'ucrtbase', 'api-ms-', 'libgcc', 'libstdc++', 'libwinpthread', 'concrt', 'vcomp'))
                    or k in VC32)
    grew = True; plugins = set()
    while grew:
        grew = False
        own = {k for k in seen if ownlib(k)}
        for d in sorted(idx):
            if d.endswith('.dll') and d not in seen and d != 'dbghelp.dll' and is32(idx[d]) and own & set(imports(idx[d])):
                seen.add(d); opt.append(d); grew = True
                for e in imports(idx[d]):
                    if e in idx and e not in seen and e != 'dbghelp.dll' and is32(idx[e]): seen.add(e); opt.append(e)
                plugins.add(d)
    # a plug-in so small it imports nothing of the program's (VLC's dummy outputs and mixers get the core's functions
    # handed to them) still exports the entry points its kind shares: those names find the rest of the kind
    if plugins:
        sys.path.insert(0, HERE); from pe2mac.rewrite import PE
        def exps(k):
            try: return {n for n in PE(idx[k]).exports if isinstance(n, str) and not n.startswith('Dll')}
            except Exception: return set()
        common = set.intersection(*[exps(k) for k in sorted(plugins)[:8]])
        if common:
            for d in sorted(idx):
                if d.endswith('.dll') and d not in seen and is32(idx[d]) and common <= exps(d): seen.add(d); opt.append(d)
    return need, opt

def os_imports(paths):
    """{dll: set(names)} the given modules import by name"""
    sys.path.insert(0, HERE); from pe2mac.rewrite import PE
    import struct
    out = {}
    for p in paths:
        pe = PE(p); rva = pe.dirs[1][0]
        while rva:
            oft, _, _, nm, ft = struct.unpack_from('<IIIII', pe.b, pe.off(rva)); rva += 20
            if not nm: break
            dll = pe.b[pe.off(nm):].split(b'\0')[0].decode('latin1').lower(); t = oft or ft
            while True:
                e = pe.u32(t); t += 4
                if not e: break
                if not e & 0x80000000: out.setdefault(dll, set()).add(pe.b[pe.off(e) + 2:].split(b'\0')[0].decode('latin1'))
    return out

def gui_mode(paths):
    """A program with a real window interface (common controls, common dialogs, or many window and drawing functions
    the classic game runtime does not have) is built with the full 32-bit window layer (runtime/gui32*.m). Games keep
    the classic runtime (runtime/user32.m). DAISY_GUI32=1/0 forces the choice."""
    f = os.environ.get('DAISY_GUI32')
    if f in ('0', '1'): return f == '1', 'forced by DAISY_GUI32'
    imp = os_imports(paths)
    if 'comctl32.dll' in imp or 'comdlg32.dll' in imp: return True, 'imports common controls or dialogs'
    rt = os.path.join(HERE, 'runtime'); have = set()
    for fn, dll in (('user32.m', 'user32'), ('client_misc.c', 'gdi32')):
        for m in re.finditer(r'^\s*(?:NATIVE|CDECL)\(' + dll + r', *([A-Za-z0-9_]+)', open(os.path.join(rt, fn)).read(), re.M): have.add((dll + '.dll', m.group(1)))
    lack = sorted(n for d in ('user32.dll', 'gdi32.dll') for n in imp.get(d, ()) if (d, n) not in have)
    if len(lack) >= 8: return True, f'{len(lack)} window or drawing functions the game runtime lacks'
    return False, (f'game runtime ({len(lack)} lacking: ' + ' '.join(lack) + ')') if lack else 'game runtime'

def steam_ok(jobs):
    """a Steam game gets the bridge; its tables are made on this Mac from Valve's own download (tools/steam_sdk.py)"""
    if not any(os.path.basename(j[0]).lower() == 'steam_api.dll' for j in jobs): return False
    r = subprocess.run([sys.executable, '-I', '-B', '-B', os.path.join(HERE, 'tools', 'steam_sdk.py')], capture_output=True, text=True)
    print('steam bridge:', (r.stdout.strip() or r.stderr.strip() or 'FAILED: no answer').splitlines()[-1])
    return r.returncode == 0


# libraries the 32-bit window layer implements (w64/*.m in DAISY_W32 mode); their argument sizes go in every build
WINDOW_LAYER_DLLS = ('user32', 'gdi32', 'imm32', 'comctl32', 'comdlg32', 'shell32', 'uxtheme', 'dwmapi', 'gdiplus')
VC32 = ('vcruntime140.dll', 'msvcp140.dll', 'msvcp140_1.dll', 'msvcp140_2.dll', 'msvcp140_atomic_wait.dll',
        'msvcp140_codecvt_ids.dll', 'concrt140.dll', 'vcomp140.dll', 'vcruntime140_threads.dll')

def crt_family(d):
    d = d.lower().split('.')[0]
    return d.startswith(('api-ms-win-crt-', 'ucrtbase', 'vcruntime')) or re.fullmatch(r'msvcr(t|\d*)d?', d) is not None

def stage_d3d8to9(gamedir, bridge):
    """Stage an explicitly selected x86 bridge before discovering VC runtimes and game imports."""
    import struct
    from pathlib import Path
    sys.path.insert(0, HERE)
    from pe2mac.rewrite import PE

    try:
        pe = PE(bridge)
        header = struct.unpack_from('<I', pe.b, 0x3c)[0]
        is_dll = struct.unpack_from('<H', pe.b, header + 22)[0] & 0x2000
        imports = os_imports([bridge])
        if not is_dll or not pe.exports.get('Direct3DCreate8') or 'Direct3DCreate9' not in imports.get('d3d9.dll', ()):
            raise SystemExit(f'{bridge}: expected a PE32 bridge exporting Direct3DCreate8 and importing Direct3DCreate9')
        index = lib_index(gamedir)
        old = index.get('d3d8.dll')
        if old:
            if Path(old).read_bytes() != pe.b:
                raise SystemExit(f'--d3d8to9 refuses to replace {old}. Use a separate game copy.')
            return
        dest = Path(gamedir) / 'd3d8.dll'
        with dest.open('xb') as f:
            try:
                f.write(pe.b)
                f.flush()
            except OSError:
                dest.unlink()
                raise
        lib_index.cache_clear()
        print(f'Staged Direct3D 8 to 9 bridge: {dest}')
    except (OSError, struct.error, IndexError, ValueError, TypeError) as exc:
        raise SystemExit(f'Cannot stage --d3d8to9 {bridge}: {exc}') from exc


def add_vc32(gamedir):
    """Microsoft's x86 Visual C++ runtime (kit/sys32) for a program that uses it without shipping it: the C runtime
    itself is runtime/crt32.c, but C++ exceptions, RTTI and the C++ library come from these DLLs, rewritten with the
    program. Returns the ones added."""
    src = os.environ.get('DAISY_SYS32') or os.path.join(HERE, 'sys32')
    if not os.path.isdir(src): return []
    sys.path.insert(0, HERE); from pe2mac.rewrite import PE
    import struct
    def imports(p):
        try: pe = PE(p)
        except Exception: return []
        out = []; rva = pe.dirs[1][0]
        while rva:
            _, _, _, nm, _ = struct.unpack_from('<IIIII', pe.b, pe.off(rva)); rva += 20
            if not nm: break
            out.append(pe.b[pe.off(nm):].split(b'\0')[0].decode('latin1').lower())
        return out
    idx = lib_index(gamedir); want, crt = set(), False
    for p in idx.values():
        b = open(p, 'rb').read(4096)
        try:
            if b[:2] != b'MZ' or struct.unpack_from('<H', b, struct.unpack_from('<I', b, 0x3c)[0] + 4)[0] != 0x14c: continue
        except struct.error: continue
        for d in imports(p):
            if d in idx: continue
            if d in VC32: want.add(d)
            elif crt_family(d): crt = True
    if crt or want: want.add('vcruntime140.dll')
    added, q = [], sorted(want)
    while q:
        d = q.pop(0)
        if d in idx or d in added or not os.path.exists(os.path.join(src, d)): continue
        dst = os.path.join(gamedir, d); subprocess.run(['/bin/cp', os.path.join(src, d), dst], check=True); added.append(d)
        q += [x for x in imports(dst) if x in VC32]
    if added: lib_index.cache_clear(); print('added the Visual C++ runtime:', ' '.join(added))
    return added

def main():
    try: build_jobs.check()
    except ValueError as e: raise SystemExit(f'error: {e}')
    plugin = '--plugin' in sys.argv
    # --arch x86_64 (the default), arm64 (lifted to native Apple silicon code), or universal (both, in one binary)
    argv, arch = list(sys.argv), os.environ.get('DAISY_ARCH', 'x86_64')
    if '--d3d8to9' in argv:
        k = argv.index('--d3d8to9')
        if k + 1 == len(argv) or argv[k + 1].startswith('--') or '--auto' not in argv:
            raise SystemExit('Use --auto --d3d8to9 /path/to/d3d8.dll')
        bridge = argv[k + 1]
        del argv[k:k + 2]
    else:
        bridge = None
    if '--arch' in argv:
        k = argv.index('--arch'); arch = argv[k + 1]; del argv[k:k + 2]
    if arch not in ('x86_64', 'arm64', 'universal'): raise SystemExit(f'--arch {arch}: want x86_64, arm64 or universal')
    archs = ['x86_64', 'arm64'] if arch == 'universal' else [arch]
    gamedir, outdir, exe, dlls = argv[1], argv[2], argv[3], [a for a in argv[4:] if a != '--plugin']
    buildcache.stats.output = os.path.abspath(outdir)
    os.makedirs(outdir, exist_ok=True); optional = set()
    if bridge is not None and dlls[:1] != ['--auto']:
        raise SystemExit('--d3d8to9 requires --auto immediately after the executable')
    if dlls[:1] == ['--auto']:
        # names after --auto are modules no scan can find, needed as well: a 32-bit Unity game's Mono runtime and its
        # ahead-of-time images (<assembly>.dll.dll), whose names Mono makes while it runs (docs/UNITY.md 7)
        extra = [d.lower() for d in dlls[1:]]
        if bridge is not None: stage_d3d8to9(gamedir, bridge)
        vc = add_vc32(gamedir)
        need, opt = auto_modules(gamedir, exe); need += [d for d in vc if d not in need and d not in opt]
        need += [d for d in extra if d not in need and d not in opt]; dlls = need + opt; optional = {prefix(d) for d in opt}
        print('modules:', ' '.join(dlls))
    jobs, regs, base = [], [], 0x01000000
    for name in [exe] + dlls:
        path = find(gamedir, name)
        import struct
        b = open(path, 'rb').read(4096); pe = struct.unpack_from('<I', b, 0x3c)[0]
        size = struct.unpack_from('<I', b, pe + 24 + 56)[0]
        if name == exe:
            mb = struct.unpack_from('<I', b, pe + 24 + 28)[0]; exe_lo, exe_hi = mb, mb + size
        else:
            # libraries go one after another but never inside the program's own range: a 25 MB program at 0x400000
            # reaches past 0x01000000, and a library placed there was overwritten by the program's tables
            if base < exe_hi and base + size > exe_lo: base = (exe_hi + 0xffff) & ~0xffff
            mb = base; base = (base + size + 0xffff) & ~0xffff
        jobs.append((path, prefix(name), mb, os.path.join(outdir, prefix(name))))
        regs.append((os.path.basename(path), prefix(name), size, os.path.relpath(path, gamedir).replace(os.sep, '/')))
    if base > 0x1e800000: raise SystemExit('modules do not fit below 0x1e800000')
    # Each rewriter holds about 400 bytes of memory per byte of the module it rewrites (measured: a 16.6 MB program
    # peaked at 6.5 GB). One worker per core on a big game used more memory than the Mac has and froze it, so the
    # workers together are kept under half the Mac's memory, and the biggest module may run alone.
    try: mem = int(subprocess.run(['/usr/sbin/sysctl', '-n', 'hw.memsize'], capture_output=True, text=True).stdout)
    except ValueError: mem = 8 << 30
    sizes = sorted((os.path.getsize(j[0]) for j in jobs), reverse=True) or [0]
    budget, used, workers = mem // 2, 0, 0
    for sz in sizes:
        if workers and used + 400 * sz > budget: break
        used += 400 * sz; workers += 1
    workers = max(1, min(workers, os.cpu_count() or 6))
    if 'x86_64' in archs: print(f'rewriting with {workers} at a time (memory {mem >> 30} GB, largest module {sizes[0] >> 20} MB)')
    ajobs = [j + (a,) for a in archs for j in jobs]
    intel, arm = [j for j in ajobs if j[4] != 'arm64'], [j for j in ajobs if j[4] == 'arm64']
    def progress(part): print('@P rewrite %.4f' % part, flush=True)
    if intel:
        with ProcessPoolExecutor(max_workers=workers) as ex:
            done = 0; tot = sum(os.path.getsize(j[0]) for j in jobs)
            for j, r in zip(intel, ex.map(one, intel)):
                print(r, flush=True); done += os.path.getsize(j[0]) / len(archs); progress(done / tot)
    if arm: all_a64(arm, workers, lambda part: progress(1 - (1 - part) / len(archs)))
    # a rewrite the system killed among the parallel ones (Reactive Drop's 12 MB client.dll died with no message
    # beside nine others, and rewrote alone in 69 s) gets one more try by itself before it counts as failed
    for j in [j for j in ajobs if not os.path.exists(objpath(j))]:
        print('retrying alone:', os.path.basename(j[0]), flush=True)
        if j[4] == 'arm64': all_a64([j])
        else: print(one(j), flush=True)
    bad = [j for j in jobs if not all(os.path.exists(objpath(j + (a,))) for a in archs)]
    if any(j[1] not in optional for j in bad): raise SystemExit('a needed module was not rewritten: ' + ' '.join(os.path.basename(j[0]) for j in bad if j[1] not in optional))
    for j in bad: print('left out (did not rewrite):', os.path.basename(j[0]))
    jobs = [j for j in jobs if j not in bad]; regs = [r for r in regs if r[1] not in {j[1] for j in bad}]
    with open(os.path.join(outdir, 'modules.c'), 'w') as f:
        f.write('#include "pe2.h"\n')
        for _, p, _s, _r in regs: f.write(f'extern const pe2_moddesc {p}_mod;\n')
        f.write('const pe2_modreg pe2_modules[] = {\n')
        for n, p, sz, rel in regs: f.write(f'    {{"{n}", &{p}_mod, {sz:#x}, "{rel}"}},\n')
        f.write('    {0, 0, 0, 0}};\n')
        f.write(f'const char *pe2_program_exe = "{os.path.basename(find(gamedir, exe))}";\n')
        # argument sizes of the Windows functions the program imports: one DAISY does not have yet becomes a stub
        # that returns 0 and keeps the stack right (runtime/loader.c), instead of stopping the program
        import gzip, json
        try: sizes = json.load(gzip.open(os.path.join(HERE, 'tools', 'apiargs.json.gz'), 'rt'))
        except OSError: sizes = {}
        mine = {n.lower() for n, *_ in regs}; rows = set()
        # every function of the libraries the window layer implements: a stub there that ignores its arguments
        # (or one found with GetProcAddress) must still pop what Windows pops (runtime/w32glue.m desc_prepare)
        for b in WINDOW_LAYER_DLLS:
            if b + '.dll' in mine: continue
            for n, k in sizes.get(b, {}).items(): rows.add((b, n, k))
        for dll, names in os_imports([j[0] for j in jobs]).items():
            if dll in mine: continue
            b = dll.rsplit('.', 1)[0]; t = sizes.get(b, {})
            for n in names:
                if n in t: rows.add((b, n, t[n]))
                elif crt_family(b): rows.add((b, n, 0))
        f.write('const pe2_apiarg pe2_api_args[] = {\n')
        for b, n, k in sorted(rows): f.write(f'    {{"{b}", "{n}", {k}}},\n')
        f.write('    {0, 0, 0}};\n' + f'const uint32_t pe2_napi_args = {len(rows)};\n')
    rt = os.path.join(HERE, 'runtime')
    gui, why = gui_mode([j[0] for j in jobs])
    if plugin: gui, why = True, 'a plug-in (its editor is a window)'
    print('window layer:', 'full (32-bit GUI)' if gui else 'classic', '-', why)
    guifiles = {'gui32.m', 'gui32_font.m', 'gui32_more.m', 'gui32_wapi.m', 'w32glue.m'}
    srcs = [os.path.join(rt, f) for f in sorted(os.listdir(rt)) if f.endswith(('.c', '.s', '.m'))
            and (f not in guifiles if not gui else f != 'user32.m')
            and (f != 'steam32.c' or steam_ok(jobs))]   # the Steam bridge: only for a Steam game
    exe_out = os.path.join(outdir, os.path.splitext(os.path.basename(exe))[0].lower())
    started = time.monotonic()
    outs = []
    for a in archs:
        out_a = exe_out if len(archs) == 1 else f'{exe_out}.{a}'
        r = link(a, gui, plugin, rt, outdir, out_a, srcs, [objpath(j + (a,)) for j in jobs])
        if r.returncode:
            print('@P compile 1.0', flush=True); print(r.stderr[-4000:]); sys.exit(r.returncode)
        outs.append(out_a)
    if len(outs) > 1:
        r = subprocess.run(['lipo', '-create', '-output', exe_out] + outs, capture_output=True, text=True)
        if r.returncode: print(r.stderr); sys.exit(r.returncode)
        for o in outs: os.remove(o)
    buildcache.stats.elapsed('app', started)
    print('@P compile 1.0', flush=True); print('linked ' + exe_out + (f' ({" + ".join(archs)})' if arch != 'x86_64' else ''))

def link(arch, gui, plugin, rt, outdir, exe_out, srcs, objs):
    if arch == 'arm64':
        # arm64: the x86-64 glue is replaced by runtime/arm64/glue.c, and nothing is linked below 4 GB (arm64 macOS
        # refuses a small page zero); guest memory is a window the glue maps (runtime/pe2.h)
        srcs = [f for f in srcs if not f.endswith('.s')] + [os.path.join(rt, 'arm64', 'glue.c')]
        # the window layer's functions get typed arm64 invokers (runtime/w32glue.m call16); each file is compiled
        # as a wrapper that includes it, so the invokers see its static functions
        defs = (['-DPE2_GUI32'] if gui else []) + (['-DPE2_PLUGIN'] if plugin else [])
        for k, f in enumerate(srcs):
            if os.path.basename(f) in ('gui32.m', 'gui32_font.m', 'gui32_more.m', 'gui32_wapi.m', 'w32glue.m'):
                o = os.path.join(outdir, 'a64inv_' + os.path.basename(f))
                r = subprocess.run([sys.executable, '-I', '-B', os.path.join(HERE, 'tools', 'a64thunks.py'), '--invokers', f, o, '-I', rt] + defs, capture_output=True, text=True)
                if r.returncode: return r
                print(r.stdout.strip().splitlines()[0] if r.stdout.strip() else f'{f}: no invokers')
                srcs[k] = o
        cmd = CC_A64 + ['-O1', '-g', '-w'] + (['-DPE2_GUI32'] if gui else []) + (['-DPE2_PLUGIN'] if plugin else []) + ['-I', rt, '-I', steam_sdk.folder(), f'-ffile-prefix-map={HERE}=.', f'-ffile-prefix-map={os.path.abspath(outdir)}=.', '-o', exe_out] + srcs + [os.path.join(outdir, 'modules.c')] + objs + \
              [*buildcache.LINK_GUEST, '-Wl,-U,_pe2_layer_trace', '-Wl,-U,_pe2_present_surface', '-Wl,-w',
               '-framework', 'Cocoa', '-framework', 'Metal', '-framework', 'QuartzCore', '-framework', 'IOSurface', '-framework', 'OpenGL', '-framework', 'CoreGraphics', '-framework', 'CoreText', '-framework', 'ImageIO', '-framework', 'CoreServices', '-framework', 'AudioToolbox', '-framework', 'CoreAudio', '-framework', 'GameController', '-framework', 'Security']
        return subprocess.run(cmd, capture_output=True, text=True)
    cmd = CC + ['-O1', '-g', '-w'] + (['-DPE2_GUI32'] if gui else []) + (['-DPE2_PLUGIN'] if plugin else []) + ['-I', rt, '-I', steam_sdk.folder(), f'-ffile-prefix-map={HERE}=.', f'-ffile-prefix-map={os.path.abspath(outdir)}=.', '-o', exe_out] + srcs + [os.path.join(outdir, 'modules.c')] + objs + \
          ['-Wl,-U,_pe2_layer_trace', '-Wl,-U,_pe2_present_surface',   # weak hooks of the 64-bit layer (w64/d9glue.m): absent here, so 0
           '-Wl,-pagezero_size,0x1000', '-Wl,-image_base,0xa0000000', '-Wl,-no_pie', '-Wl,-no_fixup_chains', '-Wl,-w',   # without -no_fixup_chains a newer linker ignores the load address
          
           '-framework', 'Cocoa', '-framework', 'Metal', '-framework', 'QuartzCore', '-framework', 'IOSurface', '-framework', 'OpenGL', '-framework', 'CoreGraphics', '-framework', 'CoreText', '-framework', 'ImageIO', '-framework', 'CoreServices', '-framework', 'AudioToolbox', '-framework', 'CoreAudio', '-framework', 'GameController', '-framework', 'Security'] + (['-framework', 'CoreText'] if gui else [])
    return subprocess.run(cmd, capture_output=True, text=True)

if __name__ == '__main__':
    with buildcache.session():
        main()
    buildcache.stats.report()
