#!/usr/bin/env python3
"""Vertex + geometry, or vertex + hull + domain, as ONE vertex shader that reads its own vertices (done once, at build).
merge(vs, gs=.. | hs=..,ds=.., layout=[(name, index, format, slot, offset, class, step)], cps=n) -> (text, notes) or a reason it cannot.
Where the device has mesh shaders, patches() gives tessellation two shaders instead, which cost far less.
With mesh=True, vertex + geometry become a MESH shader instead: a vertex shader has to run both stages again for every corner it
draws, also for primitives that emit nothing; a mesh shader runs them once per input primitive and hands on only what was emitted.
Hidden buffers, space 2000: t0 draw numbers {index bytes, first, base vertex, start instance, strip, index residue, primitives (mesh), 0, stride[16], residue[16]},
t1 indices, t2.. one per vertex buffer slot used.
With layout None the vertex layout is not in the shader, so one shader does for every layout and can be made before anyone has played: t2.. is
then one buffer per vertex input (notes "inputs": [(NAME, index)]), and t0 has a row for each at byte ROWS: {stride, address residue,
instances per step (0 per vertex, ~0 never), form = bits | kind << 8 | components << 16 | BGRA << 24}, kinds KIND. The one vertex
shader of tessellation draws a fixed grid (GRID per edge); edges are snapped to their own factor."""
import re
GRID = 16
ROWS = 256; INPUTS = 32; KIND = 'usfnm'   # w64/d3d12.h form12
COM = re.compile(r'\s+; .*$')
def clean(t): return '\n'.join(COM.sub('', l) for l in t.split('\n') if not l.startswith(';'))
class Bad(Exception): pass
class Mod:
    def __init__(s, text, k, off):
        t = clean(text); s.k = k
        for n in sorted(set(re.findall(r'^(%(?:"[^"]+"|[\w.$]+)) = type ', t, re.M)), key=len, reverse=True):
            if n.startswith(('%dx.types.', '%struct.st_Load')): continue
            new = f'%m{k}.' + re.sub(r'\W', '_', n[1:].strip('"')) ; t = re.sub(re.escape(n) + r'(?![\w.$])', lambda m: new, t)
        for n in sorted(set(re.findall(r'^define [^@\n]*(@(?:"[^"]+"|[\w.$]+))\(', t, re.M) + re.findall(r'^(@(?:"[^"]+"|[\w.$]+)) = ', t, re.M)), key=len, reverse=True):
            new = f'@m{k}.' + re.sub(r'\W', '_', n[1:].strip('"')); t = re.sub(re.escape(n) + r'(?![\w.$])', lambda m: new, t)
        t = re.sub(r'!(\d+)\b', lambda m: f'!{int(m[1]) + off}', t); t = re.sub(r'(?<=\s)#(\d+)\b', lambda m: f'#{int(m[1]) + off}', t)
        s.md = {int(m[1]): m[2] for m in re.finditer(r'^!(\d+) = (?:distinct )?!\{(.*)\}\s*$', t, re.M)}
        s.named = {m[1]: [int(x) for x in re.findall(r'!(\d+)', m[2])] for m in re.finditer(r'^!([a-z][\w.]*) = !\{(.*)\}', t, re.M)}
        s.types = dict(re.findall(r'^(%\S+) = (type .*)$', t, re.M)); s.decl = re.findall(r'^declare .*$', t, re.M); s.attr = re.findall(r'^attributes .*$', t, re.M); s.glob = re.findall(r'^@\S+ = .*$', t, re.M)
        s.fn = {m[1]: m[2] for m in re.finditer(r'^define [^@\n]*(@\S+?)\(\)[^\n]*\{\n(.*?)^\}', t, re.M | re.S)}
        e = s.md[s.named['dx.entryPoints'][0]]; s.entry = re.match(r'void \(\)\* (@\S+?|null),', e); s.entry = s.entry[1] if s.entry else None
        f = [None if x == 'null' else int(x[1:]) for x in re.findall(r'(!\d+|null)', e.split('", ', 1)[1])]; s.sigs = s.refs(f[0]) if f[0] is not None else [None] * 3; s.res = s.refs(f[1]) if f[1] is not None else [None] * 4
        s.props = {}
        if f[2] is not None:
            p = s.md[f[2]]; it = re.findall(r'i32 (\d+), (i64 -?\d+|!\d+|null)', p)
            for a, b in it: s.props[int(a)] = b
        s.minor = int(re.search(r'i32 6, i32 (\d+)', s.md[s.named['dx.shaderModel'][0]])[1])
    def refs(s, n): return [None if x.strip() == 'null' else int(x.strip()[1:]) for x in s.md[n].split(',')]
    def sig(s, w):
        """[(id, NAME, kind, [semantic index per row], cols, type, metadata number)]"""
        if s.sigs[w] is None: return []
        o = []
        for n in s.refs(s.sigs[w]):
            m = re.match(r'i32 (\d+), !"([^"]*)", i8 (\d+), i8 (\d+), !(\d+), i8 \d+, i32 (\d+), i8 (\d+)', s.md[n])
            o.append((int(m[1]), m[2].upper(), int(m[4]), [int(x) for x in re.findall(r'i32 (\d+)', s.md[int(m[5])])], int(m[7]), int(m[3]), n))
        return o
    def list(s, n): return [int(x) if x.isdigit() else x for x in re.findall(r'i32 (\d+)|(@\S+?),|float', s.md[n])]
def layout(sig):
    """slots of a signature: {(name, index): first slot}, {element: first slot}, count"""
    a, b, n = {}, {}, 0
    for i, nm, kd, ix, c, ty, _ in sig:
        b[i] = n
        for r, x in enumerate(ix): a[(nm, x)] = n + 4 * r
        n += 4 * len(ix)
    return a, b, n
class Out:
    def __init__(s): s.n = 0; s.l = []
    def t(s): s.n += 1; return f'%zz{s.n}'
    def e(s, x): s.l.append('  ' + x)
    def op(s, x): r = s.t(); s.e(f'{r} = {x}'); return r
ITY = {'f32': 'float', 'i32': 'i32', 'f16': 'half', 'i16': 'i16'}
def mul(o, a, k): return str(int(a) * k) if re.match(r'-?\d+$', a) else o.op(f'mul i32 {a}, {k}')
def add(o, a, b):
    if a.lstrip('-').isdigit() and b.lstrip('-').isdigit(): return str(int(a) + int(b))
    if b == '0': return a
    if a == '0': return b
    return o.op(f'add i32 {a}, {b}')
def rd(o, ptr, idx, ty, dst):
    p = o.op(f'getelementptr i32, i32* {ptr}, i32 {idx}')
    if ty == 'i32': o.e(f'{dst} = load i32, i32* {p}, align 4'); return
    v = o.op(f'load i32, i32* {p}, align 4')
    if ty == 'float': o.e(f'{dst} = bitcast i32 {v} to float')
    elif ty == 'half': f = o.op(f'bitcast i32 {v} to float'); o.e(f'{dst} = fptrunc float {f} to half')
    else: o.e(f'{dst} = trunc i32 {v} to i16')
def wr(o, ptr, idx, ty, v):
    p = o.op(f'getelementptr i32, i32* {ptr}, i32 {idx}')
    if ty == 'half': v = o.op(f'fpext half {v} to float'); ty = 'float'
    if ty == 'i16': v = o.op(f'zext i16 {v} to i32'); ty = 'i32'
    if ty == 'float': v = o.op(f'bitcast float {v} to i32')
    o.e(f'store i32 {v}, i32* {p}, align 4')
ARG = r'(?:i32|i8|i1) (?:%[\w.]+|-?\d+|undef|true|false)'
def body(text, hooks):
    """rewrite the dx.op calls named in hooks"""
    o = Out(); o.n = 0
    for l in text.split('\n'):
        m = re.match(r'\s*(?:(%[\w.]+) = )?(?:tail )?call (?:fast )?(\S+) @dx\.op\.(\w+)(?:\.(\w+))?\((.*)\)(?: #\d+)?(?:, !.*)?\s*$', l)
        if m and m[3] in hooks: hooks[m[3]](o, m[1], m[4], [x.strip().split(' ', 1)[1] for x in m[5].split(', ')])
        else: o.l.append(l)
    return '\n'.join(o.l)
def loadhook(ptr, cons, prod, stride):
    """reads of `cons` elements out of memory laid out as the producer wrote it"""
    el = {i: (nm, ix) for i, nm, kd, ix, c, ty, _ in cons}; pa = layout(prod)[0]
    def h(o, d, ty, a):
        ty = ITY[ty]; nm, ix = el[int(a[1])]; row = a[2]; col = a[3]; v = a[4] if len(a) > 4 else '0'
        if v == 'undef': v = '0'
        k = (nm, ix[int(row)] if row.isdigit() else ix[0])
        if k not in pa: o.e(f'{d} = bitcast {ty} {"0" if ty[0] == "i" else "0.0"} to {ty}'); return
        rowoff = '0' if row.isdigit() else mul(o, row, 4); rd(o, ptr, add(o, add(o, add(o, rowoff, str(pa[k])), col), mul(o, v, stride)), ty, d)
    return h
def storehook(ptr, prod):
    b = layout(prod)[1]
    def h(o, d, ty, a): wr(o, ptr, add(o, add(o, mul(o, a[2], 4), str(b[int(a[1])])), a[3]), ITY[ty], a[4])
    return h
def const(v): return lambda o, d, ty, a: o.e(f'{d} = add i32 {v}, 0')
def passcp(sig):
    """the body of a control point function that copies its input point, for a hull shader that has none"""
    L = []
    for i, nm, kd, ix, c, ty, _ in sig:
        t, T = ('i32', 'i32') if ty in (4, 5) else ('f32', 'float')
        for r in range(len(ix)):
            for k in range(c): L += [f'  %p{i}_{r}_{k} = call {T} @dx.op.loadInput.{t}(i32 4, i32 {i}, i32 {r}, i8 {k}, i32 %cp)', f'  call void @dx.op.storeOutput.{t}(i32 5, i32 {i}, i32 {r}, i8 {k}, {T} %p{i}_{r}_{k})']
    return '\n'.join(L) + '\n  ret void\n'
# vertex formats: DXGI -> (bits per component, kind, components); kind f half/float, u unsigned, s signed, n unorm, m snorm
FM = {2: (32, 'f', 4), 3: (32, 'u', 4), 4: (32, 'u', 4), 6: (32, 'f', 3), 7: (32, 'u', 3), 8: (32, 'u', 3), 16: (32, 'f', 2), 17: (32, 'u', 2), 18: (32, 'u', 2), 41: (32, 'f', 1), 42: (32, 'u', 1), 43: (32, 'u', 1),
      10: (16, 'f', 4), 11: (16, 'n', 4), 12: (16, 'u', 4), 13: (16, 'm', 4), 14: (16, 's', 4), 34: (16, 'f', 2), 35: (16, 'n', 2), 36: (16, 'u', 2), 37: (16, 'm', 2), 38: (16, 's', 2), 54: (16, 'f', 1), 56: (16, 'n', 1), 57: (16, 'u', 1), 58: (16, 'm', 1), 59: (16, 's', 1),
      28: (8, 'n', 4), 30: (8, 'u', 4), 31: (8, 'm', 4), 32: (8, 's', 4), 87: (8, 'n', 4), 49: (8, 'n', 2), 50: (8, 'u', 2), 51: (8, 'm', 2), 52: (8, 's', 2), 61: (8, 'n', 1), 62: (8, 'u', 1), 63: (8, 'm', 1), 64: (8, 's', 1), 24: (10, 'n', 4), 25: (10, 'u', 4)}
def ldraw(o, h, addr): return o.op(f'extractvalue %dx.types.ResRet.i32 {o.op(f"call %dx.types.ResRet.i32 @dx.op.bufferLoad.i32(i32 68, %dx.types.Handle {h}, i32 {addr}, i32 undef)")}, 0')
SUF = {'float': 'f32', 'half': 'f16'}
def outtype(ty):
    t = {9: 'float', 8: 'half', 4: 'i32', 5: 'i32', 2: 'i16', 3: 'i16'}.get(ty)
    if not t: raise Bad(f'output type {ty}')
    return t
def meshgroup(sig, slots, corners, maxv, prims):
    """how many input primitives one mesh shader group takes: at most 256 vertices, 256 primitives and 32 KB may leave it"""
    if corners == 1: raise Bad('a mesh shader puts out no points')
    if any(kd in (4, 5, 10) for _, _, kd, *_ in sig): raise Bad('a layer, viewport or primitive number belongs to a mesh shader\'s primitives')
    most = min(32, 256 // maxv, 256 // prims, 7168 // (slots * maxv))
    if most < 4: raise Bad(f'{maxv} vertices of {slots} values are too many for a mesh shader')
    return 1 << most.bit_length() - 1
def merge(vs, layout_, gs=None, hs=None, ds=None, cps=0, mesh=False):
    try: return _merge(vs, layout_, gs, hs, ds, cps, mesh)
    except Bad as e: return str(e)
def resources(M):
    """the resources of the stages M in one list for each class, numbered anew in their code"""
    minor = max(m.minor for m in M)
    if any((m.minor >= 6) != (minor >= 6) and any('createHandle' in d for d in m.decl) for m in M): raise Bad('shader models mix two ways of naming resources')
    # resources
    cls = [[], [], [], []]
    for m in M:
        for c in range(4):
            if m.res[c] is None: continue
            base = len(cls[c]); ids = m.refs(m.res[c])
            for n in ids:
                i = int(re.match(r'i32 (\d+)', m.md[n])[1]); m.md[n] = re.sub(r'^i32 \d+', f'i32 {base + i}', m.md[n]); cls[c].append(n)
            for f in m.fn: m.fn[f] = re.sub(r'(@dx\.op\.createHandle\(i32 57, i8 %d, i32 )(\d+)' % c, lambda x: f'{x[1]}{int(x[2]) + base}' if base else x[0], m.fn[f]) if base else m.fn[f]
    return cls
def vertices(V, lay, cls, minor, extra, fn):
    """the vertex shader V as a function that reads its own vertices, and what puts a primitive's vertices together"""
    slots = []; vin = V.sig(0); anyl = lay is None
    inputs = [(nm, x) for _, nm, kd, ix, *_ in vin if kd not in (1, 2) for x in ix] if anyl else []
    if len(inputs) > INPUTS: raise Bad(f'{len(inputs)} vertex inputs')
    el = {(n.upper(), i): (f, s, of, c, st) for n, i, f, s, of, c, st in lay or ()}
    for _, nm, kd, ix, c, ty, _n in vin:
        for x in ix:
            if kd in (1, 2): continue
            if (nm, x) not in el: continue
            f = el[(nm, x)]
            if f[0] not in FM: raise Bad(f'vertex format {f[0]}')
            if f[1] not in slots: slots.append(f[1])
    if anyl: slots = list(range(len(inputs)))
    slots.sort(); npull = 2 + len(slots); sb = len(cls[0])
    for i in range(npull): extra[90000 + i] = f'i32 {sb + i}, %pull.B* undef, !"", i32 2000, i32 {i}, i32 1, i32 11, i32 0, null'; cls[0].append(90000 + i)
    def handle(o, i):
        if minor < 6: return o.op(f'call %dx.types.Handle @dx.op.createHandle(i32 57, i8 0, i32 {sb + i}, i32 {i}, i1 false)')
        h = o.op(f'call %dx.types.Handle @dx.op.createHandleFromBinding(i32 217, %dx.types.ResBind {{ i32 {i}, i32 {i}, i32 2000, i8 0 }}, i32 {i}, i1 false)')
        return o.op(f'call %dx.types.Handle @dx.op.annotateHandle(i32 216, %dx.types.Handle {h}, %dx.types.ResourceProperties {{ i32 11, i32 0 }})')
    # vertex shader
    velem = {i: (nm, kd, ix) for i, nm, kd, ix, c, ty, _ in vin}
    def anyload(o, d, t, k, c):
        """component c of vertex input k, whose format, stride and step are only known when it is drawn"""
        P = handle(o, 0); at = ROWS + 16 * k; stride, res, step, form = (ldraw(o, P, at + 4 * i) for i in range(4)); inst = o.op(f'icmp ne i32 {step}, 0')
        n = o.op(f'udiv i32 %iid, {o.op(f"select i1 {inst}, i32 {step}, i32 1")}'); ix = o.op(f'select i1 {inst}, i32 {add(o, n, ldraw(o, P, 12))}, i32 {add(o, "%vid", ldraw(o, P, 8))}')
        bits = o.op(f'and i32 {form}, 255'); kind = o.op(f'and i32 {o.op(f"lshr i32 {form}, 8")}, 255'); nc = o.op(f'and i32 {o.op(f"lshr i32 {form}, 16")}, 255'); ten = o.op(f'icmp eq i32 {bits}, 10'); wide = o.op(f'icmp eq i32 {bits}, 32')
        cc = o.op(f'select i1 {o.op(f"icmp ugt i32 {form}, 16777215")}, i32 {2 - c}, i32 {c}') if c in (0, 2) else str(c); bit = o.op(f'mul i32 {bits}, {cc}')
        ad = add(o, add(o, o.op(f'mul i32 {ix}, {stride}'), res), o.op(f'select i1 {ten}, i32 0, i32 {o.op(f"lshr i32 {bit}, 3")}')); v = ldraw(o, handle(o, 2 + k), o.op(f'and i32 {ad}, -4'))
        sub = o.op(f'and i32 {ad}, 3'); sub = o.op(f'shl i32 {sub}, 3'); sh = o.op(f'select i1 {ten}, i32 {bit}, i32 {sub}'); sh = o.op(f'select i1 {wide}, i32 0, i32 {sh}')
        up = o.op(f'sub i32 32, {o.op(f"select i1 {ten}, i32 2, i32 {bits}") if c == 3 else bits}'); x = o.op(f'shl i32 {o.op(f"lshr i32 {v}, {sh}")}, {up}'); u = o.op(f'lshr i32 {x}, {up}'); s = o.op(f'ashr i32 {x}, {up}'); top = o.op(f'lshr i32 -1, {up}')
        def fl(x): return o.op(f'bitcast float {x} to i32')
        half = fl(o.op(f'call float @dx.op.legacyF16ToF32(i32 131, i32 {o.op(f"and i32 {u}, 65535")})')); un = fl(o.op(f'fdiv float {o.op(f"uitofp i32 {u} to float")}, {o.op(f"uitofp i32 {top} to float")}'))
        most = o.op(f'lshr i32 {top}, 1'); q = o.op(f'fdiv float {o.op(f"sitofp i32 {s} to float")}, {o.op(f"uitofp i32 {most} to float")}'); sn = fl(o.op(f'call float @dx.op.binary.f32(i32 35, float {q}, float -1.000000e+00)'))
        r = u
        for i, y in ((KIND.index('s'), s), (KIND.index('f'), o.op(f'select i1 {wide}, i32 {u}, i32 {half}')), (KIND.index('n'), un), (KIND.index('m'), sn)): r = o.op(f'select i1 {o.op(f"icmp eq i32 {kind}, {i}")}, i32 {y}, i32 {r}')
        r = o.op(f'select i1 {o.op(f"icmp ugt i32 {nc}, {c}")}, i32 {r}, i32 {0 if c < 3 else 1 if t[0] == "i" else 0x3f800000}')
        if t == 'float': o.e(f'{d} = bitcast i32 {r} to float')
        elif t == 'i32': o.e(f'{d} = add i32 {r}, 0')
        elif t == 'half': x = o.op(f'bitcast i32 {r} to float'); o.e(f'{d} = fptrunc float {x} to half')
        else: o.e(f'{d} = trunc i32 {r} to i16')
    def vload(o, d, ty, a):
        nm, kd, ix = velem[int(a[1])]; t = ITY[ty]
        if kd in (1, 2): o.e(f'{d} = add i32 {"%vid" if kd == 1 else "%iid"}, 0'); return
        if not a[2].isdigit(): raise Bad('a vertex input is indexed')
        if anyl: return anyload(o, d, t, inputs.index((nm, ix[int(a[2])])), int(a[3]))
        f = el.get((nm, ix[int(a[2])])); c = int(a[3])
        if not f or c >= FM[f[0]][2]: z = ('1' if c == 3 else '0'); o.e(f'{d} = bitcast {t} {z if t[0] == "i" else z + ".0"} to {t}'); return
        bits, kind, nc = FM[f[0]]; j = slots.index(f[1]); P = handle(o, 0)
        if f[3]:
            s = ldraw(o, P, 12); ix_ = add(o, s, o.op(f'udiv i32 %iid, {f[4]}') if f[4] else '0')
        else: ix_ = add(o, '%vid', ldraw(o, P, 8))
        ad = add(o, o.op(f'mul i32 {ix_}, {ldraw(o, P, 32 + 4 * f[1])}'), add(o, ldraw(o, P, 96 + 4 * f[1]), str(f[2])))
        cc = {0: 2, 1: 1, 2: 0, 3: 3}[c] if f[0] == 87 else c
        bit = {0: 0, 1: 10, 2: 20, 3: 30}[c] if bits == 10 else bits * cc; w = 2 if bits == 10 and c == 3 else bits
        ad = add(o, ad, str(bit // 32 * 4 if bits == 32 else bit // bits * (bits // 8) if bits < 32 and bits != 10 else 0)); al = o.op(f'and i32 {ad}, -4'); v = ldraw(o, handle(o, 2 + j), al)
        if bits < 32:
            sh = str(bit) if bits == 10 else o.op(f'shl i32 {o.op(f"and i32 {ad}, 3")}, 3'); v = o.op(f'lshr i32 {v}, {sh}')
            if kind in 'ms': v = o.op(f'shl i32 {v}, {32 - w}'); v = o.op(f'ashr i32 {v}, {32 - w}')
            else: v = o.op(f'and i32 {v}, {(1 << w) - 1}')
        if kind == 'f' and bits == 16: fl = o.op(f'call float @dx.op.legacyF16ToF32(i32 131, i32 {v})')
        elif kind == 'f': fl = o.op(f'bitcast i32 {v} to float')
        elif kind == 'n': fl = o.op(f'fdiv float {o.op(f"uitofp i32 {v} to float")}, {float((1 << w) - 1):.6e}')
        elif kind == 'm':
            q = o.op(f'fdiv float {o.op(f"sitofp i32 {v} to float")}, {float((1 << (w - 1)) - 1):.6e}'); fl = o.op(f'call float @dx.op.binary.f32(i32 35, float {q}, float -1.000000e+00)')
        else: fl = None
        if fl is None:
            if t == 'float': o.e(f'{d} = bitcast i32 {v} to float')
            elif t == 'i32': o.e(f'{d} = add i32 {v}, 0')
            elif t == 'half': x = o.op(f'bitcast i32 {v} to float'); o.e(f'{d} = fptrunc float {x} to half')
            else: o.e(f'{d} = trunc i32 {v} to i16')
        elif t == 'half': o.e(f'{d} = fptrunc float {fl} to half')
        elif t == 'i32': o.e(f'{d} = bitcast float {fl} to i32')
        else: o.e(f'{d} = bitcast float {fl} to float')
    vout = V.sig(1); N = layout(vout)[2]
    fn.append('define internal void @st.v(i32 %vid, i32 %iid, i32* %O) #90000 {\n' + body(V.fn[V.entry], {'loadInput': vload, 'storeOutput': storehook('%O', vout)}) + '}\n')
    def fetch(m, iid, nv, prim, ptr, step3):
        P = handle(m, 0); ibb = ldraw(m, P, 0); strip = ldraw(m, P, 16); isz = m.op(f'icmp ne i32 {strip}, 0'); odd = m.op(f'trunc i32 {prim} to i1'); sw = m.op(f'and i1 {isz}, {odd}')
        b = m.op(f'select i1 {isz}, i32 {prim}, i32 {mul(m, prim, nv)}'); ind = m.op(f'icmp ne i32 {ibb}, 0'); first = ldraw(m, P, 4); res = ldraw(m, P, 20); w32 = m.op(f'icmp eq i32 {ibb}, 4'); H = handle(m, 1)
        for c in range(nv):
            cc = m.op(f'select i1 {sw}, i32 {3 - c}, i32 {c}') if step3 and c else str(c)
            k = add(m, b, cc); off = add(m, m.op(f'mul i32 {add(m, k, first)}, {ibb}'), res); v = ldraw(m, H, m.op(f'and i32 {off}, -4'))
            lo2 = m.op(f'and i32 {off}, 2'); sh = m.op(f'shl i32 {lo2}, 3')   # (one level of f-string: Python 3.9 has no deeper)
            s16 = m.op(f'lshr i32 {v}, {sh}'); s16 = m.op(f'and i32 {s16}, 65535'); v = m.op(f'select i1 {w32}, i32 {v}, i32 {s16}'); v = m.op(f'select i1 {ind}, i32 {v}, i32 {k}')
            m.e(f'call void @st.v(i32 {v}, i32 {iid}, i32* {m.op(f"getelementptr i32, i32* {ptr}, i32 {c * N}")})')
    return handle, fetch, vout, N, {'slots': slots, 'inputs': inputs}
def hull(Hm, vout, N, fn):
    """a hull shader as two functions, one for a control point and one for the whole patch. (points in, points out, domain, partitioning, triangles)"""
    pm = Hm.md[int(Hm.props[3][1:])]; pcf = re.match(r'void \(\)\* (@\S+?),', pm); nums = [int(x) for x in re.findall(r'i32 (\d+)', pm)]
    if not pcf: raise Bad('hull shader without a patch constant function')
    cpf = Hm.fn[Hm.entry] if Hm.entry else passcp(Hm.sig(1))   # no control point function (DXBC from fxc): each point passes through
    nin, nout, dom, part, otopo = nums[:5]
    if dom not in (2, 3): raise Bad('isolines')
    cpsig, pcsig = Hm.sig(1), Hm.sig(2); Nc = layout(cpsig)[2]
    fn.append('define internal void @st.h(i32 %prim, i32 %cp, i32* %I, i32* %O) #90000 {\n' + body(cpf, {'loadInput': loadhook('%I', Hm.sig(0), vout, N), 'storeOutput': storehook('%O', cpsig), 'outputControlPointID': const('%cp'), 'primitiveID': const('%prim')}) + '}\n')
    fn.append('define internal void @st.pc(i32 %prim, i32* %I, i32* %C, i32* %P) #90000 {\n' + body(Hm.fn[pcf[1]], {'loadInput': loadhook('%I', Hm.sig(0), vout, N), 'loadOutputControlPoint': loadhook('%C', cpsig, cpsig, Nc), 'storePatchConstant': storehook('%P', pcsig), 'primitiveID': const('%prim')}) + '}\n')
    return nin, nout, dom, part, otopo, cpsig, pcsig
def _merge(vs, lay, gs, hs, ds, cps, mesh=False):
    if mesh and not gs: raise Bad("only a geometry shader becomes a mesh shader")
    M = [Mod(x, k, 10000 * k) for k, x in enumerate([vs] + ([gs] if gs else [hs, ds]))]; V = M[0]; last = M[-1]; minor = max(m.minor for m in M)
    cls = resources(M); fn = []; extra = {}
    handle, fetch, vout, N, notes = vertices(V, lay, cls, minor, extra, fn)
    main = Out(); m = main; m.n = 5000
    if mesh: vid = None; iid = m.op('call i32 @dx.op.groupId.i32(i32 94, i32 1)')
    else: vid = m.op('call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)'); iid = m.op('call i32 @dx.op.loadInput.i32(i32 4, i32 1, i32 0, i8 0, i32 undef)')
    al = []
    def alloca(n, nm): al.append(f'  %{nm}.a = alloca [{max(n, 1)} x i32], align 4\n  %{nm} = getelementptr [{max(n, 1)} x i32], [{max(n, 1)} x i32]* %{nm}.a, i32 0, i32 0'); return f'%{nm}'
    if gs:
        G = last; pr = [int(x) for x in re.findall(r'i32 (\d+)', G.md[int(G.props[1][1:])])]; ip, maxv, streams, topo, inst = pr[:5]
        nv = {1: 1, 2: 2, 3: 3, 6: 4, 7: 6}[ip] if ip in (1, 2, 3, 6, 7) else None
        if nv is None: raise Bad(f"geometry input primitive {ip}")
        K = {1: 1, 2: 2, 3: 2, 4: 3, 5: 3}.get(topo)
        if not nv or not K: raise Bad(f'geometry shader topology {ip} -> {topo}')
        if streams != 1 and bin(streams).count('1') != 1: raise Bad('several output streams')
        strip = topo in (3, 5); prims = max(maxv - K + 1, 1) if strip else maxv // K; VPP = prims * K * inst; notes.update(nv=nv, vpp=VPP, out=K)
        oute = G.sig(1); Mo = layout(oute)[2]
    if gs and mesh:
        n = meshgroup(oute, Mo, K, maxv, prims); notes.update(threads=n, inst=inst); I = alloca(N * nv, 'I'); C = alloca(Mo, 'C'); W = alloca(Mo * maxv, 'W'); X = alloca(K * prims, 'X'); S = alloca(3, 'S'); A = alloca(2, 'A')
        # the counters start at the 0 of the draw numbers. As constants, a geometry shader without loops got corner numbers that are all known
        # beforehand, and Metal's compiler made wrong triangles of them, or none
        zero = ldraw(m, handle(m, 0), 28)
        for i in range(3): wr(m, S, str(i), 'i32', zero)
        for i in range(Mo): wr(m, C, str(i), 'i32', '0')
        t = m.op('call i32 @dx.op.flattenedThreadIdInGroup.i32(i32 96)'); k = add(m, mul(m, m.op('call i32 @dx.op.groupId.i32(i32 94, i32 0)'), n), t); prim = m.op(f'udiv i32 {k}, {inst}'); gi = m.op(f'urem i32 {k}, {inst}')
        m.e(f'%run = icmp ult i32 {prim}, {ldraw(m, handle(m, 0), 24)}'); m.e('br i1 %run, label %shade, label %count\nshade:')
        fetch(m, iid, nv, prim, I, nv == 3); P = ', i32* %I, i32* %C, i32* %W, i32* %X, i32* %S'; m.e(f'call void @st.g(i32 {prim}, i32 {gi}{P})'); m.e('br label %count\ncount:')
        def emit(o, d, ty, a): o.e('call void @st.emit(i32* %C, i32* %W, i32* %X, i32* %S)')
        def cut(o, d, ty, a): wr(o, '%S', '0', 'i32', '0')
        def both(o, d, ty, a): emit(o, d, ty, a); cut(o, d, ty, a)
        fn.append(f'define internal void @st.g(i32 %prim, i32 %gi{P}) #90000 {{\n' + body(G.fn[G.entry], {'loadInput': loadhook('%I', G.sig(0), vout, N), 'storeOutput': storehook('%C', oute), 'emitStream': emit, 'cutStream': cut, 'emitThenCutStream': both, 'primitiveID': const('%prim'), 'gsInstanceID': const('%gi')}) + '}\n')
        # S: vertices since the last cut, vertices, primitives. A vertex past the declared maximum is dropped, as Direct3D does
        o = Out(); rd(o, '%S', '1', 'i32', '%nv'); o.e(f'%room = icmp ult i32 %nv, {maxv}'); o.e('br i1 %room, label %put, label %end\nput:'); at = mul(o, '%nv', Mo)
        for i in range(Mo): x = f'%cv{i}'; rd(o, '%C', str(i), 'i32', x); wr(o, '%W', add(o, at, str(i)), 'i32', x)
        o.e('%nv1 = add i32 %nv, 1'); wr(o, '%S', '1', 'i32', '%nv1'); rd(o, '%S', '0', 'i32', '%len0'); o.e('%len = add i32 %len0, 1'); wr(o, '%S', '0', 'i32', '%len')
        o.e(f'%full = icmp uge i32 %len, {K}'); o.e('br i1 %full, label %done, label %end\ndone:'); rd(o, '%S', '2', 'i32', '%tri'); o.e('%tri1 = add i32 %tri, 1'); wr(o, '%S', '2', 'i32', '%tri1')
        if not strip: wr(o, '%S', '0', 'i32', '0')
        c = [o.op(f'sub i32 %nv, {K - 1 - i}') for i in range(K)]
        if K == 3 and strip: odd = o.op(f'trunc i32 {o.op("sub i32 %len, 3")} to i1'); c[1:] = [o.op(f'select i1 {odd}, i32 {c[2]}, i32 {c[1]}'), o.op(f'select i1 {odd}, i32 {c[1]}, i32 {c[2]}')]
        at = mul(o, '%tri', K)
        for i in range(K): wr(o, '%X', add(o, at, str(i)), 'i32', c[i])
        o.e('br label %end\nend:\n  ret void'); fn.append('define internal void @st.emit(i32* %C, i32* %W, i32* %X, i32* %S) #90000 {\n' + '\n'.join(o.l) + '\n}\n')
        # every thread's counts (vertices | primitives << 16), then where this thread's own go: input order is kept, and nothing else is output
        rd(m, S, '1', 'i32', '%nv'); rd(m, S, '2', 'i32', '%np'); mine = m.op(f'or i32 %nv, {m.op("shl i32 %np, 16")}'); m.e(f'store i32 {mine}, i32 addrspace(3)* {m.op(f"getelementptr [{n} x i32], [{n} x i32] addrspace(3)* @st.n, i32 0, i32 {t}")}, align 4')
        m.e('call void @dx.op.barrier(i32 80, i32 9)'); wr(m, A, '0', 'i32', '0'); wr(m, A, '1', 'i32', '0'); m.e('br label %sum\nsum:'); m.e('%si = phi i32 [ 0, %count ], [ %si1, %sum ]'); rd(m, A, '0', 'i32', '%all')
        mineq = m.op(f'icmp eq i32 %si, {t}'); rd(m, A, '1', 'i32', '%was'); wr(m, A, '1', 'i32', m.op(f'select i1 {mineq}, i32 %all, i32 %was'))
        v = m.op(f'load i32, i32 addrspace(3)* {m.op(f"getelementptr [{n} x i32], [{n} x i32] addrspace(3)* @st.n, i32 0, i32 %si")}, align 4'); wr(m, A, '0', 'i32', m.op(f'add i32 %all, {v}'))
        m.e('%si1 = add i32 %si, 1'); m.e(f'%sq = icmp eq i32 %si1, {n}'); m.e('br i1 %sq, label %out, label %sum\nout:'); rd(m, A, '0', 'i32', '%tot'); rd(m, A, '1', 'i32', '%pre')
        vb, pb = m.op('and i32 %pre, 65535'), m.op('lshr i32 %pre, 16'); m.e(f'call void @dx.op.setMeshOutputCounts(i32 168, i32 {m.op("and i32 %tot, 65535")}, i32 {m.op("lshr i32 %tot, 16")})')
        m.e('%hv = icmp ne i32 %nv, 0'); m.e('br i1 %hv, label %vl, label %pc\nvl:'); m.e('%vi = phi i32 [ 0, %out ], [ %vi1, %vl ]'); src = mul(m, '%vi', Mo); dst = m.op(f'add i32 %vi, {vb}'); b = layout(oute)[1]
        for i, _, kd, ix, c, ty, _n in oute:
            for r in range(len(ix)):
                for q in range(c): ty_ = outtype(ty); v = m.t(); rd(m, W, add(m, src, str(b[i] + 4 * r + q)), ty_, v); m.e(f'call void @dx.op.storeVertexOutput.{SUF.get(ty_, ty_)}(i32 171, i32 {i}, i32 {r}, i8 {q}, {ty_} {v}, i32 {dst})')
        m.e('%vi1 = add i32 %vi, 1'); m.e('%vq = icmp eq i32 %vi1, %nv'); m.e('br i1 %vq, label %pc, label %vl\npc:'); m.e('%hp = icmp ne i32 %np, 0'); m.e('br i1 %hp, label %pl, label %fin\npl:'); m.e('%pi = phi i32 [ 0, %pc ], [ %pi1, %pl ]')
        at = mul(m, '%pi', K); c = []
        for i in range(K): v = m.t(); rd(m, X, add(m, at, str(i)), 'i32', v); c.append(m.op(f'add i32 {v}, {vb}'))
        m.e(f'call void @dx.op.emitIndices(i32 169, i32 {m.op(f"add i32 %pi, {pb}")}, ' + ', '.join(f'i32 {x}' for x in (c + ['undef'])[:3]) + ')'); m.e('%pi1 = add i32 %pi, 1'); m.e('%pq = icmp eq i32 %pi1, %np'); m.e('br i1 %pq, label %fin, label %pl\nfin:')
    elif gs:
        I = alloca(N * nv, 'I'); C = alloca(Mo, 'C'); H_ = alloca(Mo * 3, 'H'); S = alloca(4, 'S'); R = alloca(Mo, 'R')
        prim = m.op(f'udiv i32 {vid}, {VPP}'); k = m.op(f'urem i32 {vid}, {VPP}'); gi = m.op(f'udiv i32 {k}, {prims * K}'); k = m.op(f'urem i32 {k}, {prims * K}'); want = m.op(f'udiv i32 {k}, {K}'); corner = m.op(f'urem i32 {k}, {K}')
        for i in range(3): wr(m, S, str(i), 'i32', '0')
        for i in range(Mo): wr(m, C, str(i), 'i32', '0')
        fetch(m, iid, nv, prim, I, nv == 3)
        P = ', i32* %I, i32* %C, i32* %H, i32* %S, i32* %R'; args = 'i32 %prim, i32 %gi, i32 %want, i32 %corner' + P; m.e(f'call void @st.g(i32 {prim}, i32 {gi}, i32 {want}, i32 {corner}{P})')
        def emit(o, d, ty, a): o.e('call void @st.emit(i32 %want, i32 %corner, i32* %C, i32* %H, i32* %S, i32* %R)')
        def cut(o, d, ty, a): wr(o, '%S', '0', 'i32', '0')
        def both(o, d, ty, a): emit(o, d, ty, a); cut(o, d, ty, a)
        fn.append(f'define internal void @st.g({args}) #90000 {{\n' + body(G.fn[G.entry], {'loadInput': loadhook('%I', G.sig(0), vout, N), 'storeOutput': storehook('%C', oute), 'emitStream': emit, 'cutStream': cut, 'emitThenCutStream': both, 'primitiveID': const('%prim'), 'gsInstanceID': const('%gi')}) + '}\n')
        o = Out()
        for g in (1, 0):
            for i in range(Mo): v = o.op(f'load i32, i32* {o.op(f"getelementptr i32, i32* %H, i32 {g * Mo + i}")}, align 4'); wr(o, '%H', str((g + 1) * Mo + i), 'i32', v)
        for i in range(Mo): v = o.op(f'load i32, i32* {o.op(f"getelementptr i32, i32* %C, i32 {i}")}, align 4'); wr(o, '%H', str(i), 'i32', v)
        rd(o, '%S', '0', 'i32', '%len0'); o.e('%len = add i32 %len0, 1'); wr(o, '%S', '0', 'i32', '%len'); o.e(f'%full = icmp uge i32 %len, {K}'); o.e('br i1 %full, label %done, label %end\ndone:')
        rd(o, '%S', '1', 'i32', '%tri'); o.e('%tri1 = add i32 %tri, 1'); wr(o, '%S', '1', 'i32', '%tri1')
        if not strip: wr(o, '%S', '0', 'i32', '0')
        o.e('%hit = icmp eq i32 %tri, %want'); o.e('br i1 %hit, label %take, label %end\ntake:'); wr(o, '%S', '2', 'i32', '1'); age = o.op(f'sub i32 {K - 1}, %corner')
        if K == 3 and strip: oddt = o.op(f'trunc i32 {o.op("sub i32 %len, 3")} to i1'); c1 = o.op('icmp ne i32 %corner, 0'); sw = o.op(f'and i1 {oddt}, {c1}'); age = o.op(f'select i1 {sw}, i32 {o.op("sub i32 %corner, 1")}, i32 {age}')
        hb = mul(o, age, Mo)
        for i in range(Mo): x = f'%hv{i}'; rd(o, '%H', add(o, hb, str(i)), 'i32', x); wr(o, '%R', str(i), 'i32', x)
        o.e('br label %end\nend:\n  ret void'); fn.append('define internal void @st.emit(i32 %want, i32 %corner, i32* %C, i32* %H, i32* %S, i32* %R) #90000 {\n' + '\n'.join(o.l) + '\n}\n')
        rd(m, S, '2', 'i32', '%found'); good = m.op('icmp ne i32 %found, 0')
    else:
        D = M[2]; nin, nout, dom, part, otopo, cpsig, pcsig = hull(M[1], vout, N, fn)
        Nc, Np = layout(cpsig)[2], layout(pcsig)[2]; I = alloca(N * nin, 'I'); C = alloca(Nc * nout, 'C'); P_ = alloca(Np, 'P'); oute = D.sig(1); R = alloca(layout(oute)[2], 'R')
        VPP = GRID * GRID * (3 if dom == 2 else 6); notes.update(nv=nin, vpp=VPP, out=3); prim = m.op(f'udiv i32 {vid}, {VPP}'); k = m.op(f'urem i32 {vid}, {VPP}')
        for i in range(Np): wr(m, P_, str(i), 'i32', '0')
        fetch(m, iid, nin, prim, I, False)
        for c in range(nout): m.e(f'call void @st.h(i32 {prim}, i32 {c}, i32* {I}, i32* {m.op(f"getelementptr i32, i32* {C}, i32 {c * Nc}")})')
        m.e(f'call void @st.pc(i32 {prim}, i32* {I}, i32* {C}, i32* {P_})')
        pa = layout(pcsig)[0]; ne = 3 if dom == 2 else 4; F = []; good = None
        for e in range(ne):
            f = m.t(); rd(m, P_, str(pa[('SV_TESSFACTOR', e)]), 'float', f); g = m.op(f'fcmp ogt float {f}, 0.000000e+00'); good = g if good is None else m.op(f'and i1 {good}, {g}')
            c = m.op(f'call float @dx.op.unary.f32(i32 28, float {f})'); c = m.op(f'call float @dx.op.binary.f32(i32 35, float {c}, float 1.000000e+00)'); F.append(m.op(f'call float @dx.op.binary.f32(i32 36, float {c}, float {float(GRID):.6e})'))
        GF = f'{float(GRID):.6e}'
        def snap(w, f):
            """a point on an edge, moved to the nearest of the edge's own steps, the same from either end"""
            lo = m.op(f'fcmp ole float {w}, 5.000000e-01'); r = m.op(f'fsub float 1.000000e+00, {w}'); x = m.op(f'select i1 {lo}, float {w}, float {r}'); x = m.op(f'fadd float {m.op(f"fmul float {x}, {f}")}, 5.000000e-01')
            x = m.op(f'call float @dx.op.unary.f32(i32 27, float {x})'); x = m.op(f'fdiv float {x}, {f}'); return m.op(f'select i1 {lo}, float {x}, float {m.op(f"fsub float 1.000000e+00, {x}")}')
        flip = otopo == 4
        if dom == 2:
            t = m.op(f'udiv i32 {k}, 3'); c = m.op(f'urem i32 {k}, 3'); tf = m.op(f'uitofp i32 {t} to float'); th = m.op(f'fadd float {tf}, 5.000000e-01'); r = m.op(f'call float @dx.op.unary.f32(i32 24, float {th})'); r = m.op(f'fptoui float {r} to i32')
            q = m.op(f'sub i32 {t}, {m.op(f"mul i32 {r}, {r}")}'); j = m.op(f'lshr i32 {q}, 1'); dn = m.op(f'trunc i32 {q} to i1'); is1 = m.op(f'icmp eq i32 {c}, 1'); is2 = m.op(f'icmp eq i32 {c}, 2')
            if flip: is1, is2 = is2, is1
            z1, z2 = m.op(f'zext i1 {is1} to i32'), m.op(f'zext i1 {is2} to i32'); dz = m.op(f'zext i1 {dn} to i32')
            # up: (r,j) (r+1,j) (r+1,j+1); down: (r,j) (r+1,j+1) (r,j+1)
            row = add(m, r, m.op(f'select i1 {dn}, i32 {z1}, i32 {m.op(f"or i32 {z1}, {z2}")}')); col = add(m, j, m.op(f'select i1 {dn}, i32 {m.op(f"or i32 {z1}, {z2}")}, i32 {z2}'))
            fr = m.op(f'fdiv float {m.op(f"uitofp i32 {row} to float")}, {GF}'); w = m.op(f'fdiv float {m.op(f"uitofp i32 {col} to float")}, {GF}'); u = m.op(f'fsub float 1.000000e+00, {fr}'); v = m.op(f'fsub float {fr}, {w}')
            e0 = m.op(f'icmp eq i32 {row}, {GRID}'); e2 = m.op(f'icmp eq i32 {col}, 0'); e1 = m.op(f'icmp eq i32 {row}, {col}')
            sw0 = snap(w, F[0]); w0 = sw0; v0 = m.op(f'fsub float 1.000000e+00, {sw0}')  # u = 0
            sw1 = snap(w, F[1]); u1 = m.op(f'fsub float 1.000000e+00, {sw1}')  # v = 0
            sw2 = snap(v, F[2]); u2 = m.op(f'fsub float 1.000000e+00, {sw2}')  # w = 0
            for cond, (a, b, d_) in ((e0, ('0.0', v0, w0)), (e1, (u1, '0.0', sw1)), (e2, (u2, sw2, '0.0'))): u, v, w = (m.op(f'select i1 {cond}, float {x}, float {y}') for x, y in ((a, u), (b, v), (d_, w)))
        else:
            t = m.op(f'udiv i32 {k}, 6'); c = m.op(f'urem i32 {k}, 6'); x0 = m.op(f'urem i32 {t}, {GRID}'); y0 = m.op(f'udiv i32 {t}, {GRID}')
            X = (0, 1, 0, 0, 1, 1); Y = (0, 0, 1, 1, 0, 1)
            if flip: X, Y = Y, X
            bx = sum(b << i for i, b in enumerate(X)); by = sum(b << i for i, b in enumerate(Y)); dx = m.op(f'and i32 {m.op(f"lshr i32 {bx}, {c}")}, 1'); dy = m.op(f'and i32 {m.op(f"lshr i32 {by}, {c}")}, 1'); x = add(m, x0, dx); y = add(m, y0, dy)
            u = m.op(f'fdiv float {m.op(f"uitofp i32 {x} to float")}, {GF}'); v = m.op(f'fdiv float {m.op(f"uitofp i32 {y} to float")}, {GF}'); w = '0.0'
            ea = m.op(f'icmp eq i32 {x}, 0'); eb = m.op(f'icmp eq i32 {y}, 0'); ec = m.op(f'icmp eq i32 {x}, {GRID}'); ed = m.op(f'icmp eq i32 {y}, {GRID}'); u0, v0 = u, v
            for cond, e in ((ea, 0), (ec, 2)): v = m.op(f'select i1 {cond}, float {snap(v0, F[e])}, float {v}')
            for cond, e in ((eb, 1), (ed, 3)): u = m.op(f'select i1 {cond}, float {snap(u0, F[e])}, float {u}')
        m.e(f'call void @st.d(i32 {prim}, float {u}, float {v}, float {w}, i32* {C}, i32* {P_}, i32* {R})')
        fn.append('define internal void @st.d(i32 %prim, float %u, float %v, float %w, i32* %C, i32* %P, i32* %O) #90000 {\n' + domain(D, cpsig, pcsig, Nc, storehook('%O', oute)) + '}\n')
    # outputs
    b = layout(oute)[1]
    for i, nm, kd, ix, c, ty, _ in [] if mesh else oute:
        for r in range(len(ix)):
            for q in range(c):
                t = outtype(ty)
                v = m.t(); rd(m, R, str(b[i] + 4 * r + q), t, v)
                if kd == 3: v = m.op(f'select i1 {good}, float {v}, float {"1.0" if q == 3 else "2.0"}')
                m.e(f'call void @dx.op.storeOutput.{SUF.get(t, t)}(i32 5, i32 {i}, i32 {r}, i8 {q}, {t} {v})')
    m.e('ret void'); fn.append('define void @main() {\n' + '\n'.join(al) + '\n' + '\n'.join(m.l) + '\n}\n')
    return module(M, cls, fn, oute, minor, extra, ('ms', notes['threads'], notes['threads'] * maxv, notes['threads'] * prims, K - 1, 0) if mesh else ('vs',)), notes
def worst(quad, most, k):
    """how many parts of k triangles the strips of the largest patch have (tessellate.hlsl strip)"""
    parts = lambda n: -(-n // k)
    if quad: return 4 * parts(2 * most - 2) + (most - 2) * parts(2 * most - 4)
    return sum(3 * parts(2 * n - 2) for n in range(most, 1, -2)) + most % 2
def patches(vs, lay, hs, ds, compiled):
    """vertex, hull and domain shader as an amplification and a mesh shader: (their two texts, notes) or a reason it cannot. The stages
    before the domain shader run once per patch, and the patch gets the triangles that its factors ask for. compiled(stage 0 or 1,
    {name: value}) is the text of tools/tessellate.hlsl, where the game's stages go."""
    try: return _patches(vs, lay, hs, ds, compiled)
    except Bad as e: return str(e)
def _patches(vs, lay, hs, ds, compiled):
    V, H, D = Mod(vs, 0, 0), Mod(hs, 1, 10000), Mod(ds, 0, 0); oute = D.sig(1)
    if any(kd in (4, 5, 10) for _, _, kd, *_ in oute): raise Bad("a layer, viewport or primitive number belongs to a mesh shader's primitives")
    if (V.minor >= 6) != (H.minor >= 6): raise Bad('shader models mix two ways of naming resources')
    minor = max(V.minor, H.minor); cls = resources([V, H]); fn = []; extra = {}
    handle, fetch, vout, N, notes = vertices(V, lay, cls, minor, extra, fn)
    nin, nout, dom, part, otopo, cpsig, pcsig = hull(H, vout, N, fn); Nc = layout(cpsig)[2] * nout; W = Nc + layout(pcsig)[2]; pa = layout(pcsig)[0]
    top = re.search(r'float ([\d.e+-]+)\s*$', H.md[int(H.props[3][1:])]); most = max(2, min(64, int(float(top[1]) + .999))) if top else 64
    at = [pa.get((nm, i)) for nm, n in (('SV_TESSFACTOR', dom + 1), ('SV_INSIDETESSFACTOR', dom - 1)) for i in range(n)]
    if None in at: raise Bad('a tessellation factor is missing')
    v = min(128, 7168 // max(layout(oute)[2], 1)) & ~3; n = 32
    while n and (2 + 9 * n + n * W > 4096 or n * worst(dom == 3, most, v - 2) > 1024): n //= 2
    if not n: raise Bad(f'{W} values for each patch are too many')
    load = 4 * (2 + 9 * n + n * W); notes.update(nv=nin, vpp=0, out=3, threads=v, inst=1, patches=n)
    opts = {'W': W, 'G': n, 'V': v, 'P': max(v - 2, min(256, 2 * v - 32)), 'T': v, 'QUAD': int(dom == 3), 'PART': part if part in (3, 4) else 1, 'FLIP': int(otopo == 4), 'MOST': most, 'AT': '{' + ','.join(str(Nc + a) for a in at) + '}'}
    def frame(stage, k):
        m = Mod(compiled(stage, opts), k, 10000 * k); return m, re.sub(r', !(?:tbaa|llvm\.loop) !\d+', '', m.fn[m.entry])
    # the vertex and hull shaders of one patch
    A, main = frame(0, 2); m = Out(); al = [f'  %I.a = alloca [{N * nin} x i32], align 4\n  %I = getelementptr [{N * nin} x i32], [{N * nin} x i32]* %I.a, i32 0, i32 0']
    m.e(f'%run = icmp ult i32 %prim, {ldraw(m, handle(m, 0), 24)}'); m.e('br i1 %run, label %shade, label %none\nnone:\n  ret i32 0\nshade:'); m.e(f'%C = getelementptr [{W} x i32], [{W} x i32]* %D, i32 0, i32 0'); m.e(f'%P = getelementptr [{W} x i32], [{W} x i32]* %D, i32 0, i32 {Nc}')
    fetch(m, '%iid', nin, '%prim', '%I', False)
    for c in range(nout): m.e(f'call void @st.h(i32 %prim, i32 {c}, i32* %I, i32* {m.op(f"getelementptr i32, i32* %C, i32 {c * (Nc // nout)}")})')
    m.e('call void @st.pc(i32 %prim, i32* %I, i32* %C, i32* %P)\n  ret i32 1')
    fn.append(f'define internal i32 @st.p(i32 %prim, i32 %iid, [{W} x i32]* %D) #90000 {{\n' + '\n'.join(al + m.l) + '\n}\n')
    main, k = re.subn(r'call fastcc i32 @m2\.\S*?st_patch\S*?\(', 'call i32 @st.p(', main); assert k == 1
    one = module([V, H, A], cls, fn + [f'define void @main() {{\n{main}}}\n'], [], minor, extra, ('as', n, load))
    # the domain shader of one point
    T, main = frame(1, 1); cls = resources([D]); o = Out(); load_ = re.search(r'(%\S+) = call %struct\.st_Load\*', main)[1]
    put = re.search(r'(?:  call void @dx\.op\.storeVertexOutput\.f32\(i32 171, .*\n){4}', main); u, p = [x[0] for x in re.findall(r'float (\S+), i32 (\S+)\)', put[0])], re.search(r'i32 (\S+)\)', put[0])[1]
    q = o.op(f'bitcast float {u[3]} to i32'); w = o.op(f'mul i32 {q}, {W}'); b = o.op(f'load i32, i32* {o.op(f"getelementptr %struct.st_Load, %struct.st_Load* {load_}, i32 0, i32 0")}, align 4')
    c, s = (o.op(f'getelementptr %struct.st_Load, %struct.st_Load* {load_}, i32 0, i32 6, i32 {x}') for x in (w, o.op(f'add i32 {w}, {Nc}')))
    o.e(f'call void @st.d(i32 {o.op(f"add i32 {b}, {q}")}, float {u[0]}, float {u[1]}, float {u[2]}, i32* {c}, i32* {s}, i32 {p})'); main = main.replace(put[0], '\n'.join(o.l) + '\n')
    # every component is written once, x before y: Apple's converter crashes when a mesh shader writes them in another order
    slots, first, last = {}, [], Out()
    for i, nm, kd, ix, c, ty, _ in oute:
        ty_ = outtype(ty)
        for r in range(len(ix)):
            for q in range(c):
                slots[i, r, q] = name = f'%O.{i}.{r}.{q}'; first.append(f'  {name} = alloca {ty_}, align 4'); value = f'%o.{i}.{r}.{q}'; last.e(f'{value} = load {ty_}, {ty_}* {name}, align 4')
                last.e(f'call void @dx.op.storeVertexOutput.{SUF.get(ty_, ty_)}(i32 171, i32 {i}, i32 {r}, i8 {q}, {ty_} {value}, i32 %at)')
    first += [f'  store {t} {"0" if t[0] == "i" else "0.0"}, {t}* {n}, align 4' for n, t in (re.match(r'  (\S+) = alloca (\w+)', x).groups() for x in first)]
    def out(o, d, ty, a):
        if (k := (int(a[1]), int(a[2]), int(a[3]))) in slots: o.e(f'store {ITY[ty]} {a[4]}, {ITY[ty]}* {slots[k]}, align 4')
    label, text = re.match(r'((?:[-\w.$]+:.*\n)?)([\s\S]*)', domain(D, cpsig, pcsig, Nc // nout, out).lstrip('\n')).groups()
    text = label + '\n'.join(first) + '\n' + text.replace('  ret void', '  br label %written') + 'written:\n' + '\n'.join(last.l) + '\n  ret void\n'
    fn = ['define internal void @st.d(i32 %prim, float %u, float %v, float %w, i32* %C, i32* %P, i32 %at) #90000 {\n' + text + '}\n', f'define void @main() {{\n{main}}}\n']
    return one, module([D, T], cls, fn, oute, D.minor, {}, ('ms', v, v, opts['P'], 2, load)), notes
def domain(D, cpsig, pcsig, n, store):
    """the body of a domain shader that reads its patch at %C and %P"""
    def place(o, d, ty, a): o.e(f'{d} = fadd float {("%u", "%v", "%w")[int(a[1])]}, 0.0')
    return body(D.fn[D.entry], {'loadInput': loadhook('%C', D.sig(0), cpsig, n), 'loadPatchConstant': loadhook('%P', D.sig(2), pcsig, 0), 'storeOutput': store, 'domainLocation': place, 'primitiveID': const('%prim')})
def module(M, cls, fn, oute, minor, extra, kind):
    """The text of a module with the functions fn, whose entry is @main. kind: ('vs',), ('ms', threads, vertices, primitives, 1 lines or
    2 triangles, bytes of its payload) or ('as', threads, bytes of the payload)"""
    mesh = kind[0] == 'ms'
    types = {'%pull.B': 'type { i32 }', '%dx.types.ResRet.i32': 'type { i32, i32, i32, i32, i32 }', '%dx.types.Handle': 'type { i8* }'}
    if minor >= 6: types.update({'%dx.types.ResBind': 'type { i32, i32, i32, i8 }', '%dx.types.ResourceProperties': 'type { i32, i32 }'})
    for x in M: types.update(x.types)
    decl = {}
    for x in M:
        for d in x.decl: decl.setdefault(re.search(r'@[\w.]+', d)[0], d)
    if mesh:
        for n, d in (('groupId.i32', 'i32 @dx.op.groupId.i32(i32, i32) #90001'), ('flattenedThreadIdInGroup.i32', 'i32 @dx.op.flattenedThreadIdInGroup.i32(i32) #90001'), ('barrier', 'void @dx.op.barrier(i32, i32) #90003'), ('setMeshOutputCounts', 'void @dx.op.setMeshOutputCounts(i32, i32, i32) #90002'), ('emitIndices', 'void @dx.op.emitIndices(i32, i32, i32, i32, i32) #90002'), *((f'storeVertexOutput.{SUF.get(t, t)}', f'void @dx.op.storeVertexOutput.{SUF.get(t, t)}(i32, i32, i32, i8, {t}, i32) #90002') for t in ('float', 'half', 'i32', 'i16'))): decl['@dx.op.' + n] = f'declare {d}'
    for n, d in (('loadInput.i32', 'i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32)'), ('bufferLoad.i32', '%dx.types.ResRet.i32 @dx.op.bufferLoad.i32(i32, %dx.types.Handle, i32, i32)'), ('unary.f32', 'float @dx.op.unary.f32(i32, float)'), ('binary.f32', 'float @dx.op.binary.f32(i32, float, float)'), ('legacyF16ToF32', 'float @dx.op.legacyF16ToF32(i32, i32)'), ('storeOutput.f32', 'void @dx.op.storeOutput.f32(i32, i32, i32, i8, float)'), ('storeOutput.i32', 'void @dx.op.storeOutput.i32(i32, i32, i32, i8, i32)'), ('createHandle', '%dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1)') if minor < 6 else ('createHandleFromBinding', '%dx.types.Handle @dx.op.createHandleFromBinding(i32, %dx.types.ResBind, i32, i1)'), ('annotateHandle', '%dx.types.Handle @dx.op.annotateHandle(i32, %dx.types.Handle, %dx.types.ResourceProperties)')):
        if n == 'annotateHandle' and minor < 6: continue
        at = ' #90002' if n.startswith('storeOutput') else ' #90001'; decl.setdefault('@dx.op.' + n, f'declare {d}{at}')
    code = '\n'.join(fn); decl = {n: d for n, d in decl.items() if n + '(' in code}
    md = {}
    for x in M: md.update(x.md)
    md.update(extra); flags = 16
    for x in M: flags |= int(x.props.get(0, 'i64 0').split()[1])
    L = lambda a: ', '.join(f'!{i}' for i in a)
    for c in range(4): md[91000 + c] = L(cls[c])
    md[91004] = ', '.join(f'!{91000 + c}' if cls[c] else 'null' for c in range(4)); md[91005] = 'void ()* @main, !"main", !91006, !91004, !91010'; md[91006] = '!91007, !91008, null'; md[91007] = '!91011, !91012'; md[91008] = L(n for *_, n in oute) if oute else ''
    md[91010] = f'i32 0, i64 {flags}'; md[91011] = 'i32 0, !"SV_VertexID", i8 5, i8 1, !91013, i8 0, i32 1, i8 1, i32 0, i8 0, !91014'; md[91012] = 'i32 1, !"SV_InstanceID", i8 5, i8 2, !91013, i8 0, i32 1, i8 1, i32 1, i8 0, !91014'; md[91013] = 'i32 0'; md[91014] = 'i32 3, i32 1'
    md[91015] = f'!"vs", i32 6, i32 {minor}'; md[91016] = f'i32 1, i32 {minor}'
    if kind[0] != 'vs':
        minor = max(minor, 5); md[91006] = 'null, !91008, null' if mesh else 'null, null, null'; md[91010] = f'i32 0, i64 {flags}, i32 {9 if mesh else 10}, !91020'; md[91020] = ', '.join(['!91021', *(f'i32 {x}' for x in kind[2:])])
        md[91021] = f'i32 {kind[1]}, i32 1, i32 1'; md[91015] = f'!"{kind[0]}", i32 6, i32 {minor}'; md[91016] = f'i32 1, i32 {minor}'
    for *_, n in oute: md[n] = re.sub(r'(!"SV_PrimitiveID", i8 \d+, i8 )10(, !\d+, i8 )\d+', r'\g<1>0\g<2>1', md[n])
    # functions reached only through a merged module's own metadata are not kept
    keep = {i: x for i, x in md.items() if not re.search(r'@m\d\.', x)}; need = set(); todo = [91005, 91015, 91016] + [int(x) for x in re.findall(r'!(\d+)\b', code)]
    while todo:
        n = todo.pop()
        if n in need or n not in keep: continue
        need.add(n); todo += [int(x) for x in re.findall(r'!(\d+)\b', keep[n])]
    num = {n: i for i, n in enumerate(sorted(need))}; rn = lambda s: re.sub(r'!(\d+)\b', lambda x: f'!{num[int(x[1])]}', s)
    t = ['target datalayout = "e-m:e-p:32:32-i1:32-i8:32-i16:32-i32:32-i64:64-f16:32-f32:32-f64:64-n8:16:32:64"', 'target triple = "dxil-ms-dx"', ''] + [f'{n} = {x}' for n, x in types.items()] + [g for x in M for g in x.glob] + ([f'@st.n = external addrspace(3) global [{kind[1]} x i32], align 4'] if '@st.n' in code else []) + ['', rn(code)] + list(decl.values())
    t += [a for x in M for a in x.attr] + ['attributes #90000 = { alwaysinline nounwind }', 'attributes #90001 = { nounwind readonly }', 'attributes #90002 = { nounwind }', 'attributes #90003 = { noduplicate nounwind }', '']
    t += [f'!{n} = !{{!{num[i]}}}' for n, i in (('dx.version', 91016), ('dx.shaderModel', 91015), ('dx.resources', 91004), ('dx.entryPoints', 91005))] + [f'!{num[n]} = !{{{rn(keep[n])}}}' for n in sorted(need)]
    return '\n'.join(t) + '\n'
