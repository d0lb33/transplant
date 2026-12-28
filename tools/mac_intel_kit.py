"""Prepare static ARM libraries in a private Intel game work directory."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import codegen
import cxx_kit
from mac_intel import target


def libcxx(tmp, sdkroot, arch):
    # Use the same classic string layout and isolated std namespace as
    # Intel-on-Mac. Leave exception handling to the iOS system libc++abi.
    for name, pin in cxx_kit.PINS.items():
        archive = Path(cxx_kit.fetch(name, cxx_kit.cache_folder()))
        if hashlib.sha256(archive.read_bytes()).hexdigest() != pin['sha256']:
            raise SystemExit(f'Wrong SHA-256 for {archive}')
        with tarfile.open(archive) as tf:
            cxx_kit._safe_extract(tf, str(tmp))
    cx = tmp / f'libcxx-{cxx_kit.VER}.src'
    ca = tmp / f'libcxxabi-{cxx_kit.VER}.src'
    gen = tmp / 'gen'
    gen.mkdir()
    (gen / '__config_site').write_text(cxx_kit.CONFIG_SITE)
    shutil.copyfile(cx / 'vendor/llvm/default_assertion_handler.in', gen / '__assertion_handler')
    abi = cx / 'include/__configuration/abi.h'
    text = abi.read_text()
    if text.count(cxx_kit.ABI_ANCHOR) != 1:
        raise SystemExit('Unexpected libc++ string layout configuration')
    abi.write_text(text.replace(cxx_kit.ABI_ANCHOR, cxx_kit.ABI_NEW))
    cc = ['xcrun', 'clang++', '-target', arch, '-isysroot', sdkroot, '-std=c++23', '-O2', '-fPIC', '-nostdinc++',
          '-I', gen, '-I', cx / 'include', '-I', cx / 'src', '-I', ca / 'include', '-D_LIBCPP_BUILDING_LIBRARY',
          '-DLIBCXX_BUILDING_LIBCXXABI', '-D_LIBCPP_DISABLE_DEPRECATION_WARNINGS', '-fvisibility-inlines-hidden', '-w']

    def compile_one(name):
        obj = tmp / (name.replace('/', '_') + '.o')
        subprocess.run([*cc, '-c', cx / 'src' / (name + '.cpp'), '-o', obj], check=True)
        return obj

    sources = [n for n in cxx_kit.SOURCES if n != 'exception' and not n.startswith('filesystem/')]
    with ThreadPoolExecutor(min(10, os.cpu_count() or 2)) as pool:
        objects = list(pool.map(compile_one, sources))
    subprocess.run(['xcrun', 'libtool', '-static', '-o', tmp / 'libm64cxx.a', *objects], check=True)


def prepare(work, sdk):
    dest = work / sdk
    dest.mkdir(parents=True, exist_ok=True)
    sdkroot = subprocess.check_output(['xcrun', '--sdk', sdk, '--show-sdk-path'], text=True).strip()
    with tempfile.TemporaryDirectory(dir=dest) as directory:
        tmp = Path(directory)
        src = tmp / 'luajit/src'
        shutil.copytree(codegen.luajit_source(), tmp / 'luajit')
        subprocess.run(['make', '-C', src, '-j8', 'BUILDMODE=static', 'TARGET_SYS=iOS', 'HOST_CC=clang',
                        'STATIC_CC=clang', f'TARGET_FLAGS=-isysroot {sdkroot} -target {target(sdk)}',
                        'XCFLAGS=-DLUAJIT_DISABLE_JIT -DLUAJIT_DISABLE_FFI -DLUAJIT_UNWIND_INTERNAL',
                        'libluajit.a'], check=True)
        libcxx(tmp, sdkroot, target(sdk))
        (dest / 'luajit/src').mkdir(parents=True, exist_ok=True)
        for name in ('libm64cxx.a', 'luajit/src/libluajit.a'):
            (tmp / name).replace(dest / name)
            print('Built', dest / name)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('work', type=Path)
    parser.add_argument('--sdk', choices=['iphoneos', 'iphonesimulator', 'both'], default='both')
    args = parser.parse_args()
    for sdk in ('iphonesimulator', 'iphoneos') if args.sdk == 'both' else (args.sdk,):
        prepare(args.work.resolve(), sdk)
