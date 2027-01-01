#!/usr/bin/env python3
"""gsmerge.py <learn dir>: a geometry shader that only copies its triangle (and names a layer or viewport) is folded into the vertex
shader, once, at build. Every <merged>_<vs>_<gs>_<rs>.reqm becomes <merged>.dxc and a vs_<merged>_<rs>.req for conv12."""
import sys; sys.dont_write_bytecode = True   # no .pyc cache: it records the folder the tools ran from
import glob, os, re, subprocess, sys, tempfile
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__))); import stagemerge
DATA = os.environ.get('DAISY_DATA') or os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), '..', 'pe2mac-data')   # the developer's build data; the app passes each tool's path
DXC = os.environ.get('DAISY_DXC', os.path.join(DATA, 'sc/bin/dxc'))
LIB = os.environ.get('DAISY_DXLIB', os.path.join(DATA, 'sc/lib/libdxcompiler.dylib'))
ASM = os.environ.get('DAISY_DXASM', os.path.join(DATA, 'dxilconv/dxasm'))
MESH = 0x6d65736873686472   # the mesh form of merged stages <m> is named <m> ^ this (w64/d3d12.h mesh11)
AMPLIFY = 0x616d706c69667921    # and the amplification shader of tessellation <m> ^ this
TESSELLATOR = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'tessellate.hlsl'); FRAMES = {}
def frame(stage, opts):
    """tessellate.hlsl as the text of an amplification (0) or a mesh shader (1), for stagemerge.patches"""
    key = (stage, *sorted(opts.items()))
    if key not in FRAMES:
        with tempfile.TemporaryDirectory() as t:
            q = subprocess.run([DXC, '-T', ('as_6_5', 'ms_6_5')[stage], '-E', 'main', '-D', f'STAGE={stage}', *(x for k, v in opts.items() for x in ('-D', f'{k}={v}')), TESSELLATOR, '-Fo', t + '/f', '-Qstrip_debug', '-Qstrip_reflect'], capture_output=True, text=True)
            if q.returncode: raise stagemerge.Bad('tessellate.hlsl: ' + (q.stderr or q.stdout)[:300])
            FRAMES[key] = text(t + '/f')
    return FRAMES[key]
def text(p): return subprocess.run([DXC, '-dumpbin', p], capture_output=True, text=True, errors='replace').stdout
def md(t): return {int(m[1]): m[2] for m in re.finditer(r'^!(\d+) = (?:distinct )?!\{(.*)\}\s*$', t, re.M)}
def refs(s): return [None if x.strip() == 'null' else int(x.strip()[1:]) for x in s.split(',')]
def sig(t, which):
    """[(metadata number, fields)] of the input (0) or output (1) signature"""
    m = md(t); e = re.search(r'^!dx\.entryPoints = !\{!(\d+)', t, re.M); ent = re.findall(r'!(\d+)|null', m[int(e[1])].split('", ', 1)[1])
    s = refs(m[int(ent[0])])[which]; return [(i, m[i]) for i in refs(m[s])] if s is not None else []
F = re.compile(r'i32 (\d+), !"([^"]*)", i8 (\d+), i8 (\d+), !(\d+), i8 (\d+), i32 (\d+), i8 (\d+), i32 (-?\d+), i8 (-?\d+), (.*)$')
def passthrough(g):
    """{output element: input element} of a copying geometry shader, else a reason"""
    body = g[g.index('define void'):]; body = body[:body.index('\n}')]; ld = {}; out = {}; cur = {}; vert = 0; m = {}; col = {}
    for l in body.split('\n')[1:]:
        l = l.split(' ; ')[0].strip()
        if not l or l.startswith(';') or l == 'ret void' or l.endswith(':'): continue
        x = re.match(r'(%\S+) = call \S+ @dx\.op\.loadInput\.\w+\(i32 4, i32 (\d+), i32 (\d+), i8 (\d+), i32 (\d+)\)', l)
        if x: ld[x[1]] = tuple(int(x[k]) for k in range(2, 6)); continue
        x = re.match(r'call void @dx\.op\.storeOutput\.\w+\(i32 5, i32 (\d+), i32 (\d+), i8 (\d+), \S+ (\S+)\)', l)
        if x:
            if x[4] not in ld: return 'an output is not an input'
            cur[(int(x[1]), int(x[2]), int(x[3]))] = ld[x[4]]; continue
        if re.match(r'call void @dx\.op\.emit(Then)?(CutStream|Stream|CutStream)\(', l) or 'dx.op.emitStream' in l or 'dx.op.emitThenCutStream' in l:
            for (o, r, c), (i, r2, c2, v) in cur.items():
                if (r, c) != (r2, c2): return 'an output mixes components'
                if m.setdefault(o, i) != i: return 'an output comes from two inputs'
                col.setdefault(o, set()).add(v == vert)
            vert += 1; continue
        if 'dx.op.cutStream' in l: continue
        return 'it computes: ' + l[:70]
    if vert != 3: return f'it emits {vert} vertices'
    oe = {int(F.match(s)[1]): F.match(s) for _, s in sig(g, 1)}
    for o, same in col.items():
        # a layer or viewport may come from any corner; everything else must come from its own
        if False in same and oe[o][4] not in ('4', '5'): return 'corners are reordered'
    return m
def merge(v, g):
    m = passthrough(g)
    if isinstance(m, str): return m
    gi = {int(F.match(s)[1]): F.match(s) for _, s in sig(g, 0)}; go = {int(F.match(s)[1]): F.match(s) for _, s in sig(g, 1)}; gm = md(g); vm = md(v)
    nxt = max(vm) + 1; extra = []; done = set()
    for o, i in sorted(m.items()):
        a = gi[i]; want = (a[2].lower(), gm[int(a[5])])
        for n, s in sig(v, 1):
            b = F.match(s)
            if n in done or (b[2].lower(), vm[int(b[5])]) != want: continue
            x = go[o]; extra.append(f'!{nxt} = !{{{gm[int(x[5])]}}}')
            new = f'!{n} = !{{i32 {b[1]}, !"{x[2]}", i8 {b[3]}, i8 {x[4]}, !{nxt}, i8 {x[6]}, i32 {b[7]}, i8 {b[8]}, i32 {b[9]}, i8 {b[10]}, {b[11]}}}'
            old = f'!{n} = !{{{s}}}'
            if v.count(old) != 1: return 'signature line not unique'
            v = v.replace(old, new); nxt += 1; done.add(n); break
        else: return f'no vertex output {want}'
    return (v.rstrip() + '\n' + '\n'.join(extra) + '\n',)
D2D = os.environ.get('DAISY_DXBC2DXIL', os.path.join(DATA, 'dxilconv/dxbc2dxil'))
SPACE = {'ps': 0, 'vs': 1, 'gs': 2, 'hs': 3, 'ds': 4, 'cs': 5}   # w64/d3d12.h d11sp: one register space per Direct3D 11 stage
def parts(b): return [b[o:o + 4] for o in (int.from_bytes(b[32 + 4 * i:36 + 4 * i], 'little') for i in range(int.from_bytes(b[28:32], 'little')))]
def rts(path):
    """root signature bindings: [(visibility, class, space, first, count)], class 0 SRV, 1 UAV, 2 CBV, 3 sampler (the DXIL resource lists)"""
    r = open(path, 'rb').read()
    if r[:4] == b'DXBC':
        for i in range(int.from_bytes(r[28:32], 'little')):
            o = int.from_bytes(r[32 + 4 * i:36 + 4 * i], 'little')
            if r[o:o + 4] == b'RTS0': r = r[o + 8:o + 8 + int.from_bytes(r[o + 4:o + 8], 'little')]; break
    u = lambda o: int.from_bytes(r[o:o + 4], 'little'); ver, np_, po, ns, so = u(0), u(4), u(8), u(12), u(16); out = []
    for i in range(np_):
        ty, vis, off = u(po + 12 * i), u(po + 12 * i + 4), u(po + 12 * i + 8)
        if ty == 0:
            nr, ro = u(off), u(off + 4); st = 20 if ver == 1 else 24
            for j in range(nr):
                g = ro + st * j; n = u(g + 4); out.append((vis, [0, 1, 2, 3][u(g) & 3], u(g + 12), u(g + 8), 1 << 30 if n == 0xffffffff else n))
        elif ty == 1: out.append((vis, 2, u(off + 4), u(off), 1))
        elif ty in (2, 3, 4): out.append((vis, {2: 2, 3: 0, 4: 1}[ty], u(off + 4), u(off), 1))
    for i in range(ns): g = so + 52 * i; out.append((u(g + 48), 3, u(g + 44), u(g + 40), 1))
    return out
def respace(s, fn):
    """every resource record of a DXIL text gets the space fn(class, space, first, count) gives"""
    M = md(s); r = re.search(r'^!dx\.resources = !\{!(\d+)\}', s, re.M); new = {}
    if not r: return s
    for c, x in enumerate(refs(M[int(r[1])])):
        for y in (refs(M[x]) if x is not None else []):
            if y is None: continue
            m = re.search(r'!"[^"]*", i32 (\d+), i32 (\d+), i32 (-?\d+)', M[y])
            if m: new[y] = fn(c, int(m[1]), int(m[2]), int(m[3]))
    def node(z):   # (the inner substitution outside the f-string: Python before 3.12 refuses a backslash inside one)
        inner = re.sub(r'(!"[^"]*", i32 )\d+', lambda w: w[1] + str(new[int(z[1])]), z[2], count=1)
        return f'!{z[1]} = !{{{inner}}}'
    # from shader model 6.6 the code names the registers too, and one that is all zeroes has a short form
    def bind(z):
        lo, hi, sp, c = (int(z[k] or 0) for k in range(1, 5))
        return f'%dx.types.ResBind {{ i32 {lo}, i32 {hi}, i32 {fn(c, sp, lo, -1 if hi == -1 else hi - lo + 1)}, i8 {c} }}'
    s = re.sub(r'%dx\.types\.ResBind (?:zeroinitializer|\{ i32 (\d+), i32 (-?\d+), i32 (\d+), i8 (\d) \})', bind, s)
    return re.sub(r'^!(\d+) = !\{(.*)\}\s*$', lambda z: node(z) if int(z[1]) in new else z[0], s, flags=re.M)
def visfix(s, v, R):
    """stages merged into one vertex shader: a resource this stage reaches only through a root parameter visible to this stage alone
    moves to space + 100 * stage (tools/msc12/conv12.c moves the parameter the same way), so another stage's b0 is not taken for it"""
    def fn(c, sp, lo, n):
        hit = [e[0] for e in R if e[1] == c and e[2] == sp and e[3] <= lo and lo + max(n, 1) <= e[3] + e[4]]
        return sp + 100 * v if v in hit and 0 not in hit else sp
    return respace(s, fn) if s and R else s
def passgs(vs, n, d, vh):
    """a geometry shader that passes each point, line or triangle (n corners) on unchanged, for this vertex shader's outputs: merged with it,
    the vertex shader reads its own vertices, so indirect commands may change vertex and index buffers (w64/d3d12.h pull12)"""
    f = f'{d}/p{n}_{vh}.dxc'
    if not os.path.exists(f):
        T = {9: 'float', 4: 'int', 5: 'uint'}; m = []
        for i, nm, kd, ix, c, ty, _ in stagemerge.Mod(vs, 'p', 0).sig(1):
            for r, si in enumerate(ix): m.append(f'{T.get(ty, "float")}{c} e{i}_{r} : {nm}{si};')
        pr, st = {1: ('point', 'PointStream'), 2: ('line', 'LineStream'), 3: ('triangle', 'TriangleStream')}[n]
        src = 'struct V { ' + ' '.join(m) + f' }};\n[maxvertexcount({n})] void main({pr} V i[{n}], inout {st}<V> s) {{ [unroll] for (uint k = 0; k < {n}; k++) s.Append(i[k]); }}\n'
        with tempfile.TemporaryDirectory() as t:
            open(t + '/p.hlsl', 'w').write(src); q = subprocess.run([DXC, '-T', 'gs_6_0', '-E', 'main', t + '/p.hlsl', '-Fo', f], capture_output=True, text=True)
            if q.returncode: raise stagemerge.Bad('pass-through geometry shader: ' + (q.stderr or q.stdout)[:160])
    return text(f)
def root11(R):
    """whether these are the bindings of the root signature of every Direct3D 11 draw (w64/d3d12.h d11rs)"""
    return {e[1:] for e in R} == {e for sp in range(5) for e in ((2, sp, 0, 14), (0, sp, 0, 128), (3, sp, 0, 16))}
def own_space(s):
    """a stage of a Direct3D 11 draw with its registers moved to its own space, because the stages are merged into one shader and every
    stage has its own b0, t0 and s0"""
    M = md(s); m = re.search(r'^!dx\.shaderModel = !\{!(\d+)\}', s, re.M); k = re.search(r'!"(\w\w)"', M.get(int(m[1]), '') if m else '')
    return respace(s, lambda *_: SPACE[k[1]]) if k and k[1] in SPACE else s
def dxbc(d):
    """Shaders of a Direct3D 11 game, and those that a program gives Direct3D 12 in the older form, are DXBC: converted to DXIL in place.
    Their registers stay as they are: a Direct3D 12 root signature names them so."""
    n = bad = 0
    for f in sorted(glob.glob(d + '/*.dxc')):
        b = open(f, 'rb').read()
        if b[:4] != b'DXBC' or b'DXIL' in parts(b): continue
        q = subprocess.run([D2D, f, f + '.part'], capture_output=True, text=True)
        if q.returncode or not os.path.exists(f + '.part'): print(f'{os.path.basename(f)}: DXBC to DXIL: {(q.stderr or q.stdout)[:160]}'); bad += 1; continue
        os.replace(f + '.part', f); n += 1
    if n or bad: print(f'{n} shaders converted from DXBC to DXIL, {bad} not')
def pull(n):
    """what w64/d3d12.h merged12 and mesh11 read about merged stages: counts and slots, a mesh shader's threads and instances with the patches
    that an amplification shader takes before it, and the
    vertex inputs of a shader that was made for any vertex layout"""
    s = ' '.join(map(str, [2 + len(n['slots']), n['nv'], n['vpp'], n['out'], *n['slots']])) + '\n'
    if 'threads' in n: s += f"{n['threads']} {n['inst']} {n.get('patches', 0)}\n"
    return s + ''.join(f'* {a} {i}\n' for a, i in n['inputs'])
def main(d):
    dxbc(d); ok = bad = meshes = 0
    for p in sorted(glob.glob(d + '/*.reqm')):
        mh, vh, gh, rs = os.path.basename(p)[:-5].split('_'); req = f'{d}/vs_{mh}_{rs}.req'
        if os.path.exists(req): continue
        if not os.path.exists(f'{d}/{mh}.dxc'):
            eleven = os.path.exists(f'{d}/{rs}.rts') and root11(rts(f'{d}/{rs}.rts')); one, two = (own_space(text(f'{d}/{h}.dxc')) if eleven else text(f'{d}/{h}.dxc') for h in (vh, gh))
            r = merge(one, two)
            if isinstance(r, str): print(f'geometry shader {gh}: not folded, {r}'); bad += 1; continue
            with tempfile.TemporaryDirectory() as t:
                open(t + '/a.ll', 'w').write(r[0]); q = subprocess.run([ASM, t + '/a.ll', f'{d}/{mh}.dxc', LIB], capture_output=True, text=True)
            if q.returncode: print(f'geometry shader {gh}: assemble: {q.stdout[:200]}'); bad += 1; continue
        open(req, 'w').close(); ok += 1
    for p in sorted(glob.glob(d + '/*.reqx')):
        # the general case: geometry or tessellation stages become part of one vertex shader (stagemerge.py)
        mh, rs = os.path.basename(p)[:-5].split('_'); req = f'{d}/vx_{mh}_{rs}.req'
        L = open(p).read().split('\n'); vh, gh, hh, dh, cps = L[0].split()
        if os.path.exists(req) or (gh != '-' and gh[0] != 'p' and os.path.exists(f'{d}/vs_{int(vh, 16) * 31 % 2**64 ^ int(gh, 16):016x}_{rs}.req')): continue
        lay = None if L[1] == '*' else [(a[0], *map(int, a[1:])) for a in (x.split() for x in L[1:]) if len(a) == 7]; R = rts(f'{d}/{rs}.rts') if os.path.exists(f'{d}/{rs}.rts') else []; S = own_space if root11(R) else (lambda s: s); T = lambda h, v=0: None if h == '-' else visfix(S(text(f'{d}/{h}.dxc')), v, R)
        try: r = stagemerge.merge(T(vh), lay, gs=passgs(T(vh), int(gh[1:]), d, vh) if gh[0] == 'p' else T(gh, 4), hs=T(hh, 2), ds=T(dh, 3), cps=int(cps))
        except Exception as e: r = f'{type(e).__name__} {e}'
        if isinstance(r, str): print(f'merged stages {mh}: {r}'); bad += 1; continue
        with tempfile.TemporaryDirectory() as t:
            open(t + '/a.ll', 'w').write(r[0]); q = subprocess.run([ASM, t + '/a.ll', f'{d}/{mh}.dxc', LIB, 'inline'], capture_output=True, text=True)
        if q.returncode: print(f'merged stages {mh}: assemble: {q.stdout[:200]}'); bad += 1; continue
        os.makedirs(d + '/out', exist_ok=True)
        for f in (f'{d}/{mh}.pull', f'{d}/out/vx_{mh}_{rs}.pull'): open(f, 'w').write(pull(r[1]))
        open(req, 'w').close(); ok += 1
        # where the device has mesh shaders, a geometry shader runs once per primitive as one, and the stages before the domain shader once
        # per patch (w64/d3d12.h mesh11). The vertex shader stays for the rest
        try: r = stagemerge.patches(T(vh), lay, T(hh, 2), T(dh, 3), frame) if gh == '-' else stagemerge.merge(T(vh), lay, gs=passgs(T(vh), int(gh[1:]), d, vh) if gh[0] == 'p' else T(gh, 4), mesh=True)
        except Exception as e: r = f'{type(e).__name__} {e}'
        if isinstance(r, str): print(f'merged stages {mh}: no mesh shader, {r}'); continue
        made = [(f'{int(mh, 16) ^ x:016x}', t) for x, t in zip((MESH,) if len(r) == 2 else (AMPLIFY, MESH), r)]; bad_ = ''
        for xh, ll in made:
            with tempfile.TemporaryDirectory() as t:
                open(t + '/a.ll', 'w').write(ll); q = subprocess.run([ASM, t + '/a.ll', f'{d}/{xh}.dxc', LIB, 'inline'], capture_output=True, text=True)
            if q.returncode: bad_ = q.stdout[:200] or str(q.returncode)
        if bad_: print(f'merged stages {mh}: mesh shader, assemble: {bad_}'); continue
        for xh, _ in made:
            for f in (f'{d}/{xh}.pull', f'{d}/out/vx_{xh}_{rs}.pull'): open(f, 'w').write(pull(r[-1]))
            open(f'{d}/vx_{xh}_{rs}.req', 'w').close()
        meshes += 1
    if meshes: print(f'{meshes} of them also as mesh shaders')
    print(f'{ok} geometry/tessellation stages merged, {bad} not')
if __name__ == '__main__': main(sys.argv[1])
