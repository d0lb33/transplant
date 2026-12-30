#!/usr/bin/env python3
"""Retain a private PE32+ ARM64 translation and relink its sandboxed Mac app.

Set DAISY_MAC64_CACHE to a fresh absolute directory at conversion time.
Run this tool from the updated checkout. Use only a trusted local build cache.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor

REPO = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REPO / 'tools'))
import fault_rows  # noqa: E402

ABI = ('pinned.h', 'x86cpu.h')
FRAMEWORKS = 'Cocoa Metal QuartzCore IOSurface OpenGL AudioToolbox CoreAudio GameController Security'.split()


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def digest(path):
    h = hashlib.sha256()
    with path.open('rb') as f:
        for chunk in iter(lambda: f.read(1 << 20), b''):
            h.update(chunk)
    return h.hexdigest()


def obj(source):
    return str(source).replace('/', '_') + '.o'


def toolchain():
    return (subprocess.check_output(['xcrun', 'clang', '--version'], text=True).splitlines() +
            subprocess.check_output(['xcrun', '--sdk', 'macosx', '--show-sdk-version'], text=True).splitlines())


def capture(root, name, modules, sources):
    """Called by daisy64 in its build directory before it discards objects."""
    root = Path(root)
    require(root.is_absolute(), 'DAISY_MAC64_CACHE must be an absolute path')
    root.mkdir(mode=0o700, parents=True, exist_ok=False)
    cache = root / 'Cache'
    objects = root / 'Objects'
    objects.mkdir()
    (cache / 'src').mkdir(parents=True)
    files = [Path('src') / f for f in ('exe_main.c', 'mods.c', 'flags', 'mark/a.c', 'mark/z.c')]
    for prefix in modules:
        files.extend([Path('src') / (prefix + ext) for ext in ('.s', '.img')])
        files.extend(sorted(Path('src', prefix + '_a64').glob('*.[ch]')))
    guest = {}
    for f in files:
        dst = cache / f
        dst.parent.mkdir(exist_ok=True)
        shutil.copyfile(f, dst)
        guest[str(dst.relative_to(root))] = digest(dst)
    hashes = {}
    for source in sources:
        filename = obj(source)
        dst = objects / filename
        shutil.copyfile(Path('obj') / filename, dst)
        if '_a64/' in source or re.fullmatch(r'src/m\d+\.s', source):
            hashes[filename] = digest(dst)
    cfg = dict(arch='arm64', name=name, modules=modules, toolchain=toolchain(),
               deployment=os.environ.get('MACOSX_DEPLOYMENT_TARGET', '13.0'),
               abi={f: digest(REPO / 'runtime/arm64' / f) for f in ABI}, guest=guest)
    (cache / 'guest-objects.json').write_text(json.dumps(hashes, indent=2))
    (cache / 'manifest.json').write_text(json.dumps(cfg, indent=2))
    print(f'Kept {len(hashes)} guest objects in {root}', flush=True)


def verify(root):
    cache = root / 'Cache'
    cfg = json.loads((cache / 'manifest.json').read_text())
    require(cfg['arch'] == 'arm64' and toolchain() == cfg['toolchain'], 'Architecture or toolchain changed')
    # Early private snapshots also fingerprinted the original inputs and converter kit.
    for group in ('inputs', 'translator', 'guest'):
        for filename, expected in cfg.get(group, {}).items():
            path = (root / filename).resolve()
            require(root in path.parents and path.is_file() and digest(path) == expected,
                    'Missing or changed cache input: ' + filename)
    for f in ABI:
        expected = cfg['abi'][f] if 'abi' in cfg else cfg['translator']['Resources/kit/runtime/arm64/' + f]
        require(digest(REPO / 'runtime/arm64' / f) == expected, 'Guest ABI changed: ' + f)
    paths = [Path(f).relative_to('Cache') for f in cfg['guest']]
    guest = sorted(f for f in paths if re.fullmatch(r'src/m\d+_a64/\w+\.c', str(f)))
    images = sorted((f for f in paths if re.fullmatch(r'src/m\d+\.s', str(f))),
                    key=lambda f: int(f.stem[1:]))
    if 'modules' in cfg:
        require([f.stem for f in images] == cfg['modules'], 'Module order mismatch')
    hashes = json.loads((cache / 'guest-objects.json').read_text())
    require(guest and images and set(hashes) == {obj(f) for f in guest + images},
            'Guest object inventory mismatch')
    for filename, expected in hashes.items():
        path = root / 'Objects' / filename
        require(path.is_file() and digest(path) == expected, 'Missing or changed object: ' + filename)
    print(f'Verified {len(guest)} translated objects and {len(images)} module images.', flush=True)
    return cfg, guest, images


def run(*cmd):
    subprocess.run(cmd, check=True)


def stage(root, images):
    src = Path('src')
    src.mkdir()
    cached = root / 'Cache/src'
    shutil.copytree(REPO / 'w64', src / 'w64',
                    ignore=shutil.ignore_patterns('*.o', 'seh.s', 'steam64.m', '__pycache__'))
    for f in ABI:
        shutil.copyfile(REPO / 'runtime/arm64' / f, src / 'w64' / f)
    (src / 'runtime/arm64').mkdir(parents=True)
    for f in ('Background.h', 'ModFS.h', 'ZipFS.h', 'threads.h', 'parking.h', 'com_self.h', 'tsc.h', 'slow.h', 'arm64/spin.h'):
        shutil.copyfile(REPO / 'runtime' / f, src / 'runtime' / f)
    shutil.copytree(REPO / 'm32/shim', src / 'm32/shim')
    shutil.copyfile(cached / 'mods.c', src / 'mods.c')
    # Preserve the four generated launch settings, then use the current Mac entry point.
    settings = (cached / 'exe_main.c').read_text().splitlines(keepends=True)[:4]
    require(len(settings) == 4 and settings[-1].startswith('int w64_offline = '), 'Unexpected EXE entry point')
    main = (REPO / 'tests/w64/exe_main.c').read_text().replace('../../w64/w64.h', 'w64/w64.h')
    (src / 'exe_main.c').write_text(''.join(settings) + main)
    (src / 'mark').mkdir()
    for filename, symbol in [('a.c', 'begin'), ('z.c', 'end')]:
        (src / 'mark' / filename).write_text(
            f'__attribute__((used, aligned(16))) void a64lift_{symbol}(void) {{ __asm__ volatile("nop"); }}\n')
    for f in images:
        line = f'.incbin "{f.stem}.img"'
        text = (root / 'Cache' / f).read_text()
        require(text.count(line) == 1, 'Unexpected module assembly: ' + str(f))
        f.write_text(text.replace(line, '.byte 0'))
    return src


def build(root, guest, images, jobs):
    src = stage(root, images)
    Path('obj').mkdir()
    wd = Path.cwd()

    def compile_one(f):
        out = Path('obj') / obj(f)
        run('clang', '-arch', 'arm64', '-O1', '-g', f'-fdebug-prefix-map={wd}=.', f'-ffile-prefix-map={wd}=.',
            '-Wno-everything', '-Werror=implicit-function-declaration', '-I', 'src', '-Wa,-Isrc',
            '-DDAISY_MAC_RESOURCE_IMAGES=1', '-c', f, '-o', out)
        return out

    def thunk(f):
        out = f.with_suffix('.a64' + f.suffix)
        run(sys.executable, '-I', '-B', REPO / 'tools/a64thunks.py', f, out, '-I', 'src', '-I', 'src/w64')
        return out

    glue = src / 'w64/a64glue.c'
    sources = sorted(f for d in (src, src / 'w64') for f in d.iterdir()
                     if f.suffix in ('.m', '.c') and f != glue)
    with ThreadPoolExecutor(jobs) as pool:
        runtime = list(pool.map(thunk, sources)) + images + [glue, src / 'mark/a.c', src / 'mark/z.c']
        compiled = list(pool.map(compile_one, runtime))
    # The dispatcher uses the two markers to identify faults in translated code.
    inputs = fault_rows.link_inputs('obj', ((f, root / 'Objects' / obj(f)) for f in guest))
    link = compiled[:-1] + inputs + compiled[-1:]
    run('clang', '-arch', 'arm64', '-g', '-Wl,-w', f'-Wl,-oso_prefix,{wd}/',
        *[s for fw in FRAMEWORKS for s in ('-framework', fw)], '-o', 'bin', *link,
        *(root / 'Cache/src/flags').read_text().split())


def rebuild(root, app, cfg, guest, images, jobs):
    run('codesign', '--verify', '--deep', '--strict', app)
    ent = subprocess.check_output(['codesign', '-d', '--entitlements', ':-', app], stderr=subprocess.DEVNULL)
    require(plistlib.loads(ent).get('com.apple.security.app-sandbox') is True, 'Sandboxed template required')
    name = plistlib.loads((app / 'Contents/Info.plist').read_bytes())['CFBundleExecutable']
    require(re.fullmatch(r'[A-Za-z0-9]+', name) and name == cfg.get('name', name), 'Wrong app template')
    require((app / 'Contents/Resources/daisy-root').is_file(), 'Expected a converted Mac wrapper')
    os.environ['MACOSX_DEPLOYMENT_TARGET'] = cfg['deployment']
    with tempfile.TemporaryDirectory(dir=root, prefix='runtime-') as wd:
        prev = Path.cwd()
        try:
            os.chdir(wd)
            build(root, guest, images, jobs)
            target = Path(app.name)
            run('cp', '-cR', app, target)
            resources = target / 'Contents/Resources/GuestImages'
            resources.mkdir()
            for i, f in enumerate(images):
                shutil.copyfile(root / 'Cache' / f.with_suffix('.img'), resources / f'm{i}.img')
            exe = target / 'Contents/MacOS' / name
            Path('bin').replace(exe)
            run('strip', '-S', exe)
            Path('sandbox.plist').write_bytes(ent)
            run('codesign', '--force', '-s', '-', '--entitlements', 'sandbox.plist', target)
            run('codesign', '--verify', '--deep', '--strict', target)
            dest = Path(tempfile.mkdtemp(dir=root, prefix='relinked-')) / target
            target.rename(dest)
            print('Verified rebuilt app:', dest)
        finally:
            os.chdir(prev)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('cache', type=Path)
    mode = p.add_mutually_exclusive_group(required=True)
    mode.add_argument('--check', action='store_true', help='verify the cache without linking')
    mode.add_argument('--app', type=Path, help='original sandboxed app to clone')
    p.add_argument('--jobs', type=int, default=min(12, os.cpu_count() or 4))
    args = p.parse_args()
    require(args.jobs > 0, '--jobs must be positive')
    os.umask(0o077)
    root = args.cache.resolve()
    cfg, guest, images = verify(root)
    if args.app:
        rebuild(root, args.app.resolve(), cfg, guest, images, args.jobs)


if __name__ == '__main__':
    main()
