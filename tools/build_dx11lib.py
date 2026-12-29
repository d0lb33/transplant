#!/usr/bin/env python3
"""Rewrite Direct3D 11 shaders as Metal: one shaders.metallib and shaders.json, names = <kind>_<hash of the bytecode>.

  build_dx11lib.py <folder of .dxbc> <output folder> [--sdk macosx|iphoneos|iphonesimulator|maccatalyst] [--min-ios 18.0] [--cache <folder>]

--cache keeps each compiled shader, by its Metal source, the compiler and its options. A later run compiles only what is not
there, so one that was stopped goes on where it was, and a change here or in dxbc.py costs what it changes."""
import sys; sys.dont_write_bytecode = True   # no .pyc cache: it records the folder the tools ran from
import argparse
from concurrent.futures import ProcessPoolExecutor, ThreadPoolExecutor
import glob
import hashlib
import json
import os
import shutil
import subprocess
import tempfile
import time
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'pe2mac')); import dxbc


def fnv(b):
    h = 0xcbf29ce484222325
    for x in b: h = (h ^ x) * 0x100000001b3 & 2**64 - 1
    return h


def rewrite(job):
    """(name, bindings, problem, what a geometry shader that only names a slice, or a hull shader, reads of its vertex shader)"""
    f, tmp = job
    b = open(f, 'rb').read(); n = os.path.basename(f)
    try:
        s = dxbc.Shader(b); k = s.kind; n = f'{k}_{fnv(b):016x}'; t, bind = dxbc.rewrite(b, n)
        open(f'{tmp}/{n}.metal', 'w').write(t); return n, bind, None, (s.isgn, None, None) if k == 'hs' else None
    except dxbc.Bad as e:
        r = dxbc.slice_gs(dxbc.Shader(b)) if str(e) == 'geometry shader' else None
        return (n, None, None, r) if r else (n, None, str(e), None)
    except Exception as e:      # bytes that only look like a shader
        return n, None, f'cannot be read: {e!r}', None


def maths(name, sdk):
    """how a shader's maths is compiled. Direct3D lets a multiply and an add be one step, and asks little of pow or sin, as
    Metal does by default; infinities and NaNs still count. A vertex or domain shader stays exact: two of them that place the same
    triangle in two passes have to agree to the last bit. What a shader writes and is too large for the texture becomes the
    largest number of its format, as in Direct3D. A Mac does that by itself, but iOS would store infinity"""
    if name[:3] in ('vs_', 'ds_'): return ('-fno-fast-math',)
    return ('-fmetal-math-mode=relaxed', '-fmetal-math-fp32-functions=fast', *(['-ftexture-write-rounding-mode=rtz'] if sdk.startswith('iphone') else []))


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('src'); p.add_argument('out')
    p.add_argument('--sdk', choices=['macosx', 'iphoneos', 'iphonesimulator', 'maccatalyst'], default='macosx')
    p.add_argument('--min-ios', default='18.0')
    p.add_argument('--jobs', type=int, default=4)
    p.add_argument('--cache')
    a = p.parse_args()
    target = 'air64-apple-macos14.0' if a.sdk == 'macosx' else \
        f'air64-apple-ios{a.min_ios}' + {'iphonesimulator': '-simulator', 'maccatalyst': '-macabi'}.get(a.sdk, '')
    tools = 'macosx' if a.sdk == 'maccatalyst' else a.sdk     # Catalyst is the iOS side of the Mac's SDK
    os.makedirs(a.out, exist_ok=True)
    B, bad, jobs, gss = {}, [], [], []
    with tempfile.TemporaryDirectory() as tmp:
        with ProcessPoolExecutor(a.jobs) as ex:
            files = sorted(glob.glob(glob.escape(a.src) + '/*.dxbc'))
            for n, bind, why, slices in ex.map(rewrite, [(f, tmp) for f in files], chunksize=8):
                if slices: gss.append((n, slices))
                if slices and not bind: pass
                elif why: bad.append((n, why))
                else: B[n] = bind; jobs.append(n)
        vss = []
        if gss:
            for f in sorted(glob.glob(glob.escape(a.src) + '/vs_*.dxbc')):
                b = open(f, 'rb').read()
                try: vss.append((b, dxbc.Shader(b)))
                except Exception: pass      # named above
        for gn, (want, reg, comp) in gss:
            if reg is not None: B[gn] = {'pass': 1}
            for b, s in vss:
                if not all(any(e['name'] == w['name'] and e['idx'] == w['idx'] and e['reg'] == w['reg'] for e in s.osgn) for w in want): continue
                n = f'vs_{fnv(b):016x}__{gn}'
                try: t, bind = dxbc.rewrite(b, n, layer=(reg, comp)) if reg is not None else dxbc.rewrite(b, n, tess=True); open(f'{tmp}/{n}.metal', 'w').write(t); B[n] = bind; jobs.append(n)
                except dxbc.Bad as e: bad.append((n, str(e)))
                else: bad = [x for x in bad if reg is not None or x[0] != n[:19]]     # it only has this form

        # One process start per compile is most of the cost: find the compiler once, then hand it several files.
        metal = subprocess.run(['xcrun', '-sdk', tools, '--find', 'metal'], capture_output=True, text=True, check=True).stdout.strip()
        sdk = subprocess.run(['xcrun', '-sdk', tools, '--show-sdk-path'], capture_output=True, text=True, check=True).stdout.strip()
        version = subprocess.run([metal, '--version'], capture_output=True, text=True, check=True).stdout.split('InstalledDir')[0]
        system = subprocess.run(['xcrun', '-sdk', tools, '--show-sdk-build-version'], capture_output=True, text=True, check=True).stdout
        def kept(n):
            source = open(f'{tmp}/{n}.metal', 'rb').read()
            return os.path.join(a.cache, hashlib.sha256('\0'.join([target, version, system, *maths(n, a.sdk), '']).encode() + source).hexdigest()[:40] + '.air')
        def compile_(names):
            return subprocess.run([metal, '-target', target, '-isysroot', sdk, *maths(names[0], a.sdk), '-w', '-c'] + [n + '.metal' for n in names],
                                  cwd=tmp, capture_output=True, text=True)
        def keep(names):
            for n in names if a.cache else ():
                part = f'{places[n]}.{os.getpid()}.part'
                shutil.copyfile(f'{tmp}/{n}.air', part); os.replace(part, places[n])
        def batch(names):
            if not compile_(names).returncode: keep(names); return []
            out = []
            for n in names:
                r = compile_([n])
                if not r.returncode: keep([n])
                else: out.append((n, next((l for l in r.stderr.split('\n') if 'error' in l), '')[-160:]))
            return out
        done, new = 0, jobs
        if a.cache:
            os.makedirs(a.cache, exist_ok=True)
            places, new = {n: kept(n) for n in jobs}, []
            for n in jobs:
                try: os.link(places[n], f'{tmp}/{n}.air')
                except FileNotFoundError: new.append(n); continue
                except OSError: shutil.copyfile(places[n], f'{tmp}/{n}.air')     # another disk
                os.utime(places[n])
            done = len(jobs) - len(new)
            print(f'{done} of {len(jobs)} shaders are ready from an earlier build', flush=True)
        with ThreadPoolExecutor(a.jobs) as ex:
            kinds = [[n for n in new if maths(n, a.sdk) == m] for m in sorted({maths(n, a.sdk) for n in new})]
            groups = [k[i:i + 16] for k in kinds for i in range(0, len(k), 16)]
            for g, failed in zip(groups, ex.map(batch, groups)):
                for n, why in failed: bad.append((n, why)); del B[n]
                done += len(g)
                if done // 500 != (done - len(g)) // 500: print(f'{done}/{len(jobs)} compiled', flush=True)
        airs = [f'{n}.air' for n in jobs if n in B]
        if not airs: sys.exit(f'None of {len(files)} shaders could be built: {bad[:3]}')
        # thousands of shaders overflow one command line: gather them in an archive 500 at a time, then link the archive
        for i in range(0, len(airs), 500): subprocess.run(['xcrun', '-sdk', tools, 'metal-ar', 'q', 'all.metalar'] + airs[i:i + 500], check=True, cwd=tmp)
        out = os.path.abspath(a.out)
        subprocess.run(['xcrun', '-sdk', tools, 'metallib', '-o', f'{out}/shaders.metallib', 'all.metalar'], check=True, cwd=tmp)
        with open(f'{out}/shaders.json', 'w') as f: json.dump(B, f, separators=(',', ':'))
        for f in os.scandir(a.cache) if a.cache else ():      # of an older game version or compiler, or cut short
            if f.name.endswith(('.air', '.part')) and f.stat().st_mtime < time.time() - 60 * 86400: os.unlink(f.path)
    print(f'{len(B)} shaders built, {len(bad)} not:', bad[:10])


if __name__ == '__main__': main()
