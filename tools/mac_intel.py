"""Ahead-of-time translation of reviewed Intel Mach-O programs for the iOS library."""
from concurrent.futures import ThreadPoolExecutor
import bisect
import json
import os
from pathlib import Path
import re
import subprocess
import sys

from game_place import Problem

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / 'pe2mac'))
from pe2mac import macho64, lift_a64

# Inside the free portion of the library address plan (w64/a64glue.c).
BASE = 0x710c000000
RUNTIME = ROOT / 'runtime'


class MobileLift(lift_a64.Lifter):
    """Dispatch reviewed static library entry points through the iOS adapter."""
    def __init__(self, disc, hooks):
        super().__init__(disc, 64)
        self.hooks = hooks

    def block(self, start):
        if start not in self.hooks:
            return super().block(start)
        return (self.HEAD.format(self.B(start)) + ' {\n'
                '    extern uint64_t m64_mobile_hosts[];\n'
                f'    c->eip = m64_mobile_hosts[{self.hooks[start]}];\n'
                '    MUSTTAIL return a64_go(c);\n}\n')


def translate(m, hosts, out):
    if m.size > 0x7118000000 - BASE:
        raise Problem('Intel image exceeds the available library address range.')
    if not m.entry or not m.is_pie() or any(not path.startswith(('/usr/lib/', '/System/Library/')) for path, _ in m.dylibs):
        raise Problem("The Intel adapter needs one position-independent executable with system dependencies.")
    symbols = {n: a - m.base for a, n in m.symbols().items()}
    missing = hosts.keys() - symbols.keys()
    if missing:
        raise Problem('Missing Intel entry points: ' + ', '.join(sorted(missing)))
    hooks = {symbols[name]: i for i, name in enumerate(sorted(hosts))}
    d = macho64.Disc(m, BASE)
    d.discover()
    print('Intel code discovery:', d.stats, flush=True)
    lf = MobileLift(d, hooks)
    lf.emit('m64p0', str(out), shard_blocks=1800)
    if hooks.keys() - lf.blocks:
        raise Problem('An Intel adapter function was not translated.')
    print('Intel translation:', lf.stats, 'unsupported:', {k: len(v) for k, v in lf.unimpl.items()}, flush=True)
    calls = sorted(i.address + i.size - BASE + m.base for i in d.insns.values() if i.mnemonic.startswith('call'))
    (out / 'calls.json').write_text(json.dumps(calls))


def target(sdk):
    return 'arm64-apple-ios18.0' + ('-simulator' if sdk == 'iphonesimulator' else '')


def compile_lift(out, sdk):
    dest = out / sdk
    dest.mkdir()
    cc = ['xcrun', '--sdk', sdk, 'clang', '-target', target(sdk), '-O1', '-fno-strict-aliasing',
          '-w', '-I', RUNTIME / 'arm64']
    def compile_one(src):
        obj = dest / (src.stem + '.o')
        subprocess.run([*cc, '-c', src, '-o', obj], check=True)
        return obj
    with ThreadPoolExecutor(min(16, os.cpu_count() or 2)) as pool:
        return list(pool.map(compile_one, sorted(out.glob('m64p0_*.c'))))


def metadata(m, hosts, out):
    import cxx_kit

    slide = BASE - m.base
    (out / 'intel.img').write_bytes(m.slid_image(slide))
    asm = ['.section __DATA_CONST,__intel,regular', '.globl _intel_image', '_intel_image:', '.incbin "intel.img"',
           '.data', '.p2align 3', '.globl _m64_mobile_hosts', '_m64_mobile_hosts:']
    for key in sorted(hosts):
        if not re.fullmatch(r'_[a-zA-Z0-9_]+', hosts[key]):
            raise Problem('Invalid Intel adapter symbol.')
        asm.append(f'.quad {hosts[key]}')
    (out / 'image.s').write_text('\n'.join(asm) + '\n')
    lines = ['#include "m64.h"', 'extern const a64_mod64 m64p0_mod;', 'static const m64_bind imports[] = {']
    lazy = m.code_binds()
    for a, name, add, weak in sorted(m.binds):
        if name in ('dyld_stub_binder', '__tlv_bootstrap'):
            continue
        flags = []
        if weak:
            flags.append('M64_WEAK')
        if a in lazy:
            flags.append('M64_CODE')
        if 'St3__1' in name:
            name = cxx_kit.kit_name(name)
            flags.append('M64_CXX')
            # Indirect results in the reviewed libc++ import set. Other
            # aggregate signatures need their own ABI review before use.
            if name.endswith(('8ios_base6getlocEv', '5tellgEv', '8ios_base5imbueERKNS_6localeE')) or 'St3__dplI' in name:
                flags.append('M64_SRET')
        mask = ' | '.join(flags) or '0'
        lines.append(f'  {{{a+slide:#x}, {json.dumps(name.removeprefix("_"))}, {add}, {mask}, -1}},')
    lines += ['};', 'static const m64_urule rules[] = {']
    for ra, (reg, off, saved, start, lsda, _) in sorted(m.unwind_rules(json.loads((out / 'calls.json').read_text())).items()):
        sv = ', '.join(str(saved.get(r, 0x7fff)) for r in m.REGS)
        lines.append(f'  {{{ra+slide:#x}, {start+slide:#x}, {lsda+slide if lsda else 0:#x}, 0, {off}, {int(reg=="rbp")}, {{{sv}}}}},')
    tlv, ntlv, init, size, total = m.tlv()
    # A native C++ stream can call through an Intel subclass's vtable.
    # Give those slots precompiled callbacks before running constructors.
    starts = set(m.function_starts())
    slots = []
    labels = m.symbols(code_only=False)
    ordered = sorted(labels)
    for a in m.rebases:
        idx = bisect.bisect_right(ordered, a)
        if idx and labels[ordered[idx-1]].startswith('__ZTVNSt3__1') and m.u64(a) in starts:
            slots.append(a + slide)
    lines += ['};', 'const uint64_t intel_callbacks[] = {' + ''.join(hex(a)+',' for a in sorted(slots)) + '0};',
              'static const uint64_t inits[] = {' + ', '.join(hex(a+slide) for a in m.inits()) + '};',
              'static const m64_image program = {',
              f'  .base={BASE:#x}, .size={m.size}, .main_fn={m.entry+slide:#x}, .code=&m64p0_mod,',
              '  .binds=imports, .nbind=sizeof imports / sizeof *imports, .inits=inits, .ninit=sizeof inits / sizeof *inits,',
              f'  .tlv={tlv+slide:#x}, .ntlv={ntlv}, .tlv_init={init+slide:#x}, .tlv_init_size={size}, .tlv_size={total}',
              '};', 'static const m64_image *const images[] = {&program};',
              'const m64_program m64_prog = {images, 1, 0, 0, rules, sizeof rules / sizeof *rules};',
              'const char *const intel_host_names[] = {' + ', '.join(json.dumps(hosts[k][1:]) for k in sorted(hosts)) + ', 0};']
    # Darwin arm64 returns fpos indirectly and passes large arguments by
    # reference. SysV uses the first integer register and a stack copy.
    lines += ['#include <wchar.h>', 'typedef struct { uint64_t words[17]; } stream_pos;',
              '_Static_assert(sizeof(mbstate_t) + 8 == sizeof(stream_pos), "unexpected stream position ABI");']
    typed = []
    for addr, name in m.symbols().items():
        if not name.startswith('__ZNSt3__1') or not ('7seekoffE' in name or '7seekposE' in name):
            continue
        fn = f'seek_{addr:x}'
        typed.append((fn, addr + slide))
        if '7seekoffE' in name:
            lines += [f'static stream_pos {fn}(uint64_t self, int64_t off, int dir, unsigned mode) {{',
                      '  stream_pos pos; uint64_t args[] = {(uint64_t)&pos,self,off,dir,mode};',
                      f'  m64_call({addr+slide:#x},5,args,0,NULL,0,NULL,NULL,NULL,NULL);']
        else:
            lines += [f'static stream_pos {fn}(uint64_t self, stream_pos in, unsigned mode) {{',
                      '  stream_pos pos; uint64_t args[] = {(uint64_t)&pos,self,mode};',
                      f'  m64_call({addr+slide:#x},3,args,0,NULL,17,in.words,NULL,NULL,NULL);']
        lines.append('  return pos; }')
    lines.append('uint64_t intel_virtual(uint64_t addr) {')
    lines.extend(f'  if (addr == {a:#x}) return (uint64_t){fn};' for fn, a in typed)
    lines += ['  return m64_callback(addr); }', 'uint64_t m64_typed_guest(uint64_t addr) {']
    lines.extend(f'  if (addr == (uint64_t){fn}) return {a:#x};' for fn, a in typed)
    lines.append('  return 0; }')
    (out / 'image.c').write_text('\n'.join(lines) + '\n')


def compile_program(m, hosts, out, sdk, log, say):
    import buildcache
    import capstone

    # Keep the archive and unwind call sites together. Each build links its
    # own fresh adapter, runtime, import table and static dependencies.
    archive = out / 'translated.a'
    files = {p.name: str(p) for p in (archive, out / 'calls.json')}
    key = buildcache.key('mac-ios-intel', ('file', m.path), sorted(hosts), capstone.__version__, capstone.cs_version(),
                         ('file', __file__), ('dir', ROOT / 'pe2mac', '.py'),
                         ('dir', RUNTIME / 'arm64', ('.h', '.inc')), target(sdk),
                         subprocess.check_output(['xcrun', '--sdk', sdk, '--show-sdk-build-version']),
                         subprocess.check_output(['xcrun', '--sdk', sdk, 'clang', '--version']))
    if not buildcache.get('mac-ios-intel', key, files):
        translate(m, hosts, out)
        say('compile', 0.25, 'Compiling the translated Intel game for ARM64')
        objects = compile_lift(out, sdk)
        subprocess.run(['xcrun', 'libtool', '-static', '-o', archive, *objects], check=True, stderr=log)
        buildcache.put('mac-ios-intel', key, files)
    else:
        print('Reusing compiled Intel game for', sdk)
    return archive


def link(binary, hosts, out, sdk, work, log, say):
    m = macho64.MachO64(str(binary))
    libs = []
    if any('St3__1' in name for _, name, _, _ in m.binds):
        libs.append(work / sdk / 'libm64cxx.a')
    if any(name.startswith('_lua') for name in hosts):
        libs.append(work / sdk / 'luajit/src/libluajit.a')
    if any(not path.is_file() for path in libs):
        raise Problem(f'Prepare the Intel libraries for {sdk} in the game work folder first.')
    archive = compile_program(m, hosts, out, sdk, log, say)
    say('link', 0.48, 'Linking translated code with the iOS adapter')
    metadata(m, hosts, out)
    rt = RUNTIME / 'm64'
    guest = out / 'MacGame.dylib'
    cmd = ['xcrun', '--sdk', sdk, 'clang', '-target', target(sdk), '-O2', '-fexceptions', '-g',
           '-I', rt, '-I', RUNTIME / 'arm64', '-fno-strict-aliasing', '-dynamiclib', '-o', guest,
           '-install_name', '@rpath/MacGame.dylib', '-Wl,-no_adhoc_codesign', '-Wl,-headerpad,0x1000',
           '-Wl,-rpath,@loader_path/..', out / 'game.dylib', rt / 'm64glue.c', rt / 'm64exc.mm',
           ROOT / 'macios/Intel.c', 'image.c', 'image.s',
           *(arg for lib in [archive, *libs] for arg in ('-Xlinker', '-force_load', '-Xlinker', lib)),
           '-framework', 'Foundation', '-lc++', '-lobjc']
    subprocess.run(cmd, cwd=out, stdout=log, stderr=log, check=True)
