"""The app's shader converter (w64/dxbc.c) writes what pe2mac/dxbc.py writes, for shaders made here and for a folder of real ones.

DAISY_DXBC_DIR=<folder of .dxbc> adds that folder (a game's shaders stay private)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from concurrent.futures import ProcessPoolExecutor
import json
import os
from pathlib import Path
import random
import struct
import subprocess
import sys
import tempfile
import unittest

HERE = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(HERE / "pe2mac"))
import dxbc  # noqa: E402

OP = {n: i for i, n in enumerate(dxbc.OPS)}
KIND = {"ps": 0, "vs": 1, "gs": 2, "hs": 3, "ds": 4, "cs": 5}


def python(job):
    path, name, gs = job
    try:
        code = Path(path).read_bytes()
        if gs:
            shader = dxbc.Shader(Path(gs).read_bytes())
            if shader.kind == "hs":
                return dxbc.rewrite(code, name, tess=True)
            r = dxbc.slice_gs(shader)
            if not r:
                return None
            return dxbc.rewrite(code, name, layer=(r[1], r[2]))
        try:
            return dxbc.rewrite(code, name)
        except dxbc.Bad as e:
            return ("", {"pass": 1}) if str(e) == "geometry shader" and dxbc.slice_gs(dxbc.Shader(code)) else None
    except Exception:
        return None


def native(tool, jobs):
    given = "".join("\t".join(str(p) for p in j if p) + "\n" for j in jobs)
    out, at, got = subprocess.run([tool], input=given.encode(), stdout=subprocess.PIPE, check=True).stdout, 0, []
    for _ in jobs:
        end = out.index(b"\n", at)
        n, m = map(int, out[at:end].split())
        at = end + 1
        text, rest = out[at:at + max(n, 0)].decode(), out[at + max(n, 0):at + max(n, 0) + m].decode()
        at += max(n, 0) + m
        got.append((None, rest) if n < 0 else (text, json.loads(rest)))
    assert at == len(out)
    return got


def compare(job):
    """[(shader, what differs)], and how many were converted"""
    tool, jobs = job
    bad, done = [], 0
    for j, c in zip(jobs, native(tool, jobs)):
        p = python(j)
        if p is None or c[0] is None:
            if (p is None) != (c[0] is None):
                bad.append((str(j[0]), "only one converts it: " + (str(c[1]) if c[0] is None else "C")))
            continue
        done += 1
        if p[0] != c[0]:
            line = next((f"{a!r} != {b!r}" for a, b in zip(p[0].split("\n"), c[0].split("\n")) if a != b), "length")
            bad.append((str(j[0]), line[:400]))
        elif json.loads(json.dumps(p[1])) != c[1]:
            bad.append((str(j[0]), f"bindings {p[1]} != {c[1]}"))
    return bad, done


# ---- shaders made of tokens
def operand(kind, *index, mask=None, swizzle=None, one=None, mod=0):
    """a register with its indices (a number, or (number, operand) for a relative one)"""
    t = 2 | kind << 12 | len(index) << 20
    if mask is not None: t |= mask << 4
    elif one is not None: t |= 2 << 2 | one << 4
    else: t |= 1 << 2 | sum(c << 2 * k for k, c in enumerate(swizzle or (0, 1, 2, 3))) << 4
    tail = []
    for k, i in enumerate(index):
        if isinstance(i, tuple):
            t |= 3 << 22 + 3 * k
            tail += [i[0]] + i[1]
        else: tail.append(i)
    return [t | (1 << 31 if mod else 0)] + ([1 | mod << 6] if mod else []) + tail


def number(*v):
    return [2 | dxbc.IMM << 12, *(v if len(v) == 4 else v * 4)]


def ins(name, *operands, bits=0, off=None, tail=()):
    body = [w for o in operands for w in o] + list(tail)
    ext = [1 | (off[0] & 15) << 9 | (off[1] & 15) << 13 | (off[2] & 15) << 17] if off else []
    return [OP[name] | bits | (1 + len(ext) + len(body)) << 24 | (1 << 31 if ext else 0)] + ext + body


def signature(rows, precise=False):
    head, names = struct.pack("<2I", len(rows), 8), b""
    for name, idx, sv, kind, reg, mask, *used in rows:
        entry = struct.pack("<6I", 8 + (32 if precise else 24) * len(rows) + len(names), idx, sv, kind, reg, mask | (used or [mask])[0] << 8)
        head += bytes(4) + entry + struct.pack("<I", 1) if precise else entry      # a stream before it, a precision after it
        names += name.encode() + b"\0"
    return head + names


def container(kind, code, isgn=(), osgn=(), precise=False):
    words = [KIND[kind] << 16 | 0x50, 0] + [w for i in code for w in i]
    words[1] = len(words)
    chunks = [(b"ISG1" if precise else b"ISGN", signature(isgn, precise)), (b"OSG1" if precise else b"OSGN", signature(osgn, precise)), (b"SHEX", struct.pack(f"<{len(words)}I", *words))]
    at, table, body = 32 + 4 * len(chunks), b"", b""
    for tag, d in chunks:
        table += struct.pack("<I", at + len(body))
        body += tag + struct.pack("<I", len(d)) + d
    return b"DXBC" + bytes(16) + struct.pack("<3I", 1, at + len(body), len(chunks)) + table + body


R = lambda n, **k: operand(dxbc.TEMP, n, **k)  # noqa: E731
IN = [("SV_Position", 0, 1, 3, 0, 15), ("TEXCOORD", 0, 0, 3, 1, 3), ("TEXCOORD", 1, 0, 3, 1, 12), ("ID", 0, 0, 1, 2, 1), ("SV_IsFrontFace", 0, 9, 1, 3, 1)]
OUT = [("SV_Target", 0, 0, 3, 0, 15), ("SV_Target", 1, 0, 1, 1, 15), ("SV_Depth", 0, 0, 3, 0xffffffff, 1)]


def one_of_each():
    """name -> shader: every instruction, on its own"""
    made, a, b, c = {}, R(1, swizzle=(3, 2, 1, 0)), number(1, 2, 0x80000000, 0), operand(dxbc.CB, 0, (3, R(0, one=2)), mod=1)
    for name in dxbc.OPS:
        if name.startswith(("dcl_", "sample", "gather4", "ld", "store", "imm_", "atomic", "reserved", "hs_")) or name in (
                "customdata", "label", "if", "else", "endif", "loop", "endloop", "switch", "case", "default", "endswitch", "resinfo", "lod", "bufinfo"): continue
        d = R(0, mask=11)
        ops = {"sincos": [d, R(2, mask=6), a], "udiv": [d, R(2, mask=6), a, b], "imul": [operand(dxbc.NULL, mask=15), d, a, b], "umul": [d, R(2, mask=6), a, b], "uaddc": [d, R(2, mask=11), a, b],
               "usubb": [d, R(2, mask=11), a, b], "swapc": [d, R(2, mask=11), a, b, c], "not": [d, a], "mov": [d, c], "movc": [d, a, b, c], "ret": [], "nop": [], "sync": [], "break": [], "continue": [], "cut": [], "emit": [],
               "breakc": [a], "continuec": [a], "retc": [a], "discard": [a], "bfi": [d, a, b, c, a]}.get(name)
        if ops is None:
            three = name in ("mad", "imad", "umad", "ubfe", "ibfe")
            two = name in ("add and div dp2 dp3 dp4 eq ge iadd ieq ige ilt imax imin ine ishl ishr lt max min mul ne or udiv ult uge umax umin ushr xor").split()
            ops = [d, a, b, c][:4 if three else 3 if two else 2]
        for sat in (0, 1 << 13):
            made[f"{name}{'_sat' if sat else ''}"] = [ins(name, *ops, bits=sat)]
        made[f"{name}_out"] = [ins(name, *([operand(dxbc.OUTPUT, 1, mask=5)] + ops[1:] if ops else []), bits=1 << 18)]
    return made


DCL = [ins("dcl_globalFlags", bits=1 << 13), ins("dcl_constantbuffer", operand(dxbc.CB, 0, 9)), ins("dcl_temps", tail=[6]), ins("dcl_indexableTemp", tail=[0, 4, 4]),
       [OP["customdata"] | 3 << 11, 10, 1, 2, 3, 4, 5, 6, 7, 8], ins("dcl_input_ps", operand(dxbc.INPUT, 1, mask=15), bits=4 << 11)]


def textures():
    made, d, u, s = {}, R(0, mask=7), R(1), operand(dxbc.SAMP, 0)
    for dim in range(1, 11):
        for kind in (0x5555, 0x3333, 0x4444):
            t = operand(dxbc.RES, 0, swizzle=(2, 1, 0, 3))
            decl = [ins("dcl_resource", operand(dxbc.RES, 0), bits=dim << 11, tail=[kind]), ins("dcl_sampler", s, bits=1 << 11)]
            each = {"sample": [d, u, t, s], "sample_l": [d, u, t, s, R(2, one=1)], "sample_b": [d, u, t, s, R(2, one=1)], "sample_d": [d, u, t, s, u, R(2)], "sample_c": [d, u, t, s, R(2, one=0)], "sample_c_lz": [d, u, t, s, R(2, one=0)],
                    "gather4": [d, u, t, operand(dxbc.SAMP, 0, one=2)], "gather4_c": [d, u, t, s, R(2, one=0)], "gather4_po": [d, u, R(3), t, s], "gather4_po_c": [d, u, R(3), t, s, R(2, one=3)], "ld": [d, u, t], "ld_ms": [d, u, t, R(2, one=0)],
                    "lod": [d, u, t, s], "sampleinfo": [d, t], "bufinfo": [d, t]}
            for name, ops in each.items():
                for off in (None, (1, -2, 7)):
                    made[f"{name}_{dim}_{kind:x}_{'o' if off else ''}"] = decl + [ins(name, *ops, off=off)]
            for mode in range(3):
                made[f"resinfo_{dim}_{kind:x}_{mode}"] = decl + [ins("resinfo", R(0, mask=15), R(1, one=0), t, bits=mode << 11)]
            v = operand(dxbc.UAV, 1)
            decl = [ins("dcl_uav_typed", v, bits=dim << 11, tail=[kind])]
            made[f"uav_store_{dim}_{kind:x}"] = decl + [ins("store_uav_typed", operand(dxbc.UAV, 1, mask=15), u, R(2)), ins("sync", bits=11 << 11)]
            made[f"uav_load_{dim}_{kind:x}"] = decl + [ins("ld_uav_typed", d, u, v), ins("resinfo", R(0, mask=15), R(1, one=0), v)]
            made[f"uav_atomic_{dim}_{kind:x}"] = decl + [ins("imm_atomic_iadd", R(0, mask=1), v, u, R(2, one=0)), ins("imm_atomic_cmp_exch", R(0, mask=1), v, u, R(2, one=0), R(2, one=1)), ins("ld_uav_typed", d, u, v), ins("store_uav_typed", operand(dxbc.UAV, 1, mask=15), u, R(2))]
    return made


def memory():
    made = {}
    for name, stride in (("raw", 0), ("structured", 16)):
        tail = [stride] if stride else []
        for kind, decl in ((dxbc.UAV, f"dcl_uav_{name}"), (dxbc.RES, f"dcl_resource_{name}"), (dxbc.TGSM, f"dcl_tgsm_{name}")):
            m, a = operand(kind, 2), [R(1, one=0)] + ([number(4)] if stride else [])
            head = [ins(decl, m, tail=tail + ([64] if kind == dxbc.TGSM else []))]
            made[f"load_{name}_{kind}"] = head + [ins(f"ld_{name}", R(0, mask=13), *a, m)]
            made[f"info_{name}_{kind}"] = head + [ins("bufinfo", R(0, mask=1), m)]
            if kind == dxbc.RES: continue
            made[f"store_{name}_{kind}"] = head + [ins(f"store_{name}", operand(kind, 2, mask=7), *a, R(3)), ins("sync", bits=3 << 11)]
            for op in dxbc.OPS:
                if op.startswith("atomic_"): made[f"{op}_{name}_{kind}"] = head + [ins(op, m, R(1), R(2, one=0), R(2, one=1))]
                if op.startswith("imm_"): made[f"{op}_{name}_{kind}"] = head + [ins(op, R(0, mask=1), m, R(1), R(2, one=0), R(2, one=1))]
    return made


def tessellation(quad=False, points=True):
    """name -> shader: a vertex shader, a hull shader with each kind of phase, or one whose control points only pass, and a domain shader.

    b0 of the hull shader: x and y are the factors of the edges and the inside. b0 of the vertex shader is added to each position. The
    patch constant o[8] is made in two fork instances and a join phase: (1, 2, 3, 6), and reaches the picture through COLOR."""
    n, edges, inside = (4, 4, 2) if quad else (3, 3, 1)
    icp = lambda k, r, **s: operand(dxbc.ICP if points is False else dxbc.OCP, k, r, **s)
    out = lambda r, m: operand(dxbc.OUTPUT, r, mask=m)
    seen = [("SV_InstanceID", 0, 8, 1, 2, 1), ("POSITION", 0, 0, 3, 0, 7), ("TEXCOORD", 0, 0, 3, 1, 15)]
    link = [("POS", 0, 0, 3, 0, 15), ("COLOR", 0, 0, 3, 1, 15)]
    vs = [ins("dcl_constantbuffer", operand(dxbc.CB, 0, 2)), ins("dcl_temps", tail=[2]), ins("utof", R(0, mask=1), operand(dxbc.INPUT, 2, one=0)), ins("mad", R(1, mask=15), operand(dxbc.CB, 0, 1), R(0, one=0), operand(dxbc.INPUT, 0)),
          ins("add", out(0, 7), R(1), operand(dxbc.CB, 0, 0)), ins("mov", out(0, 8), number(0x3f800000)), ins("mov", out(1, 15), operand(dxbc.INPUT, 1)), ins("ret")]
    hs = [ins("hs_decls"), ins("dcl_input_control_point_count", bits=n << 11), ins("dcl_output_control_point_count", bits=n << 11), ins("dcl_tessellator_domain", bits=(3 if quad else 2) << 11),
          ins("dcl_tessellator_partitioning", bits=1 << 11), ins("dcl_tessellator_output_primitive", bits=3 << 11), ins("dcl_hs_max_tessfactor", tail=[0x41800000]), ins("dcl_constantbuffer", operand(dxbc.CB, 0, 1))]
    if points:
        hs += [ins("hs_control_point_phase"), ins("dcl_output", out(0, 15)), ins("dcl_output", out(1, 15)), ins("dcl_temps", tail=[1]), ins("mov", R(0, mask=1), operand(dxbc.OCPID, one=0)),
               ins("mov", out(0, 15), operand(dxbc.INPUT, (0, R(0, one=0)), 0)), ins("mov", out(1, 15), operand(dxbc.INPUT, (0, R(0, one=0)), 1)), ins("ret")]
    names = [11, 12, 13, 14, 15, 16] if quad else [17, 18, 19, 20]
    for k, name in enumerate(names):
        hs += [ins("hs_fork_phase"), ins("dcl_output_siv", out(k, 1), tail=[name]), ins("mov", out(k, 1), operand(dxbc.CB, 0, 0, one=0 if k < edges else 1)), ins("ret")]
    hs += [ins("hs_fork_phase"), ins("dcl_hs_fork_phase_instance_count", tail=[2]), ins("dcl_output", out(8, 3)), ins("dcl_temps", tail=[2]), ins("utof", R(0, mask=1), operand(dxbc.FORKID, one=0)), ins("add", R(0, mask=1), R(0), number(0x3f800000)),
           ins("if", operand(dxbc.FORKID, one=0), bits=1 << 18), ins("mov", out(8, 2), R(0, one=0)), ins("ret"), ins("endif"), ins("mov", out(8, 1), R(0)), ins("ret"),
           ins("hs_join_phase"), ins("dcl_output", out(8, 12)), ins("dcl_temps", tail=[1]), ins("mov", R(0, mask=3), operand(dxbc.PCONST, 8)), ins("add", out(8, 4), R(0, one=0), R(0, one=1)),
           ins("mul", R(0, mask=1), R(0, one=0), R(0, one=1)), ins("mul", out(8, 8), R(0, one=0), number(0x40400000)), ins("ret")]
    ds = [ins("dcl_input_control_point_count", bits=n << 11), ins("dcl_tessellator_domain", bits=(3 if quad else 2) << 11), ins("dcl_temps", tail=[4])]
    uvw = operand(dxbc.DOMAIN)
    for r, to in ((0, 0), (1, 1)):
        d = R(to, mask=15)
        if quad:      # 0 1 / 2 3: u goes from point 0 to 1, and v from 0 to 2
            ds += [ins("add", R(2, mask=15), icp(1, r), operand(dxbc.OCP, 0, r, mod=1)), ins("mad", R(2, mask=15), R(2), operand(dxbc.DOMAIN, one=0), icp(0, r)),
                   ins("add", R(3, mask=15), icp(3, r), operand(dxbc.OCP, 2, r, mod=1)), ins("mad", R(3, mask=15), R(3), operand(dxbc.DOMAIN, one=0), icp(2, r)),
                   ins("add", R(3, mask=15), R(3), R(2, mod=1)), ins("mad", d, R(3), operand(dxbc.DOMAIN, one=1), R(2))]
        else:
            ds += [ins("mul", d, icp(0, r), operand(dxbc.DOMAIN, one=0)), ins("mad", d, icp(1, r), operand(dxbc.DOMAIN, one=1), R(to)), ins("mad", d, icp(2, r), operand(dxbc.DOMAIN, one=2), R(to))]
    ds += [ins("mov", out(0, 15), R(0)), ins("mov", out(1, 15), R(1)), ins("mov", out(2, 15), operand(dxbc.PCONST, 8)), ins("mov", R(0, mask=1), operand(dxbc.PRIMID, one=0)), ins("utof", out(3, 1), R(0)), ins("mov", out(3, 6), uvw if not quad else operand(dxbc.DOMAIN, swizzle=(0, 0, 1, 1))), ins("ret")]
    ends = [("SV_Position", 0, 1, 3, 0, 15), ("COLOR", 0, 0, 3, 1, 15), ("PATCH", 0, 0, 3, 2, 15), ("WHERE", 0, 0, 3, 3, 7)]
    return {"vs": container("vs", vs, seen, link), "hs": container("hs", hs, link, link), "ds": container("ds", ds, link, ends),
            "ps": container("ps", [ins("dcl_input_ps", operand(dxbc.INPUT, k, mask=15), bits=2 << 11) for k in (1, 2, 3)] + [ins("mov", out(k - 1, 15), operand(dxbc.INPUT, k)) for k in (1, 2, 3)] + [ins("ret")],
                            ends, [("SV_Target", k, 0, 3, k, 15) for k in range(3)])}


def flow():
    a, d = R(1, one=0), R(0, mask=15)
    add = ins("add", d, R(1), operand(dxbc.INPUT, 1))
    return {"flow": [ins("if", a, bits=1 << 18), add, ins("else"), ins("loop"), ins("breakc", a), ins("switch", a), ins("case", number(1)[:1] + [1, 1, 1, 1]), add, ins("break"), ins("default"), ins("break"), ins("endswitch"), ins("endloop"), ins("endif"), ins("ret")],
            "indexed": [ins("mov", operand(dxbc.XTEMP, 0, (1, R(2, one=1)), mask=3), operand(dxbc.ICB, (0, R(0, one=3)))), ins("mov", operand(dxbc.ODEPTH, mask=1), R(1)), ins("mov", operand(dxbc.OMASK, mask=1), R(1))],
            "alone": [ins("endswitch")], "unknown": [ins("call", a)]}


class Dxbc(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.tool = f"{cls.tmp.name}/dxbc"
        subprocess.run(["clang", "-DDAISY_DXBC_TOOL", "-O1", "-g", "-Wall", "-Werror", "-fsanitize=address,undefined", "-fno-sanitize-recover=all",
                        str(HERE / "tests/ios/dxbc_main.c"), str(HERE / "w64/dxbc.c"), "-o", cls.tool], check=True)

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def files(self, shaders):
        jobs = []
        for name, data in shaders.items():
            p = Path(self.tmp.name, name + ".dxbc")
            p.write_bytes(data)
            jobs.append((p, "f_" + name, None))
        return jobs

    def test_every_instruction(self):
        shaders = {}
        for name, code in {**one_of_each(), **textures(), **memory(), **flow()}.items():
            for kind in ("ps", "vs", "cs"):
                extra = [ins("dcl_thread_group", tail=[8, 4, 1]), ins("mov", R(5, mask=7), operand(dxbc.TID)), ins("mov", R(5, mask=8), operand(dxbc.TIGF, swizzle=(0, 0, 0, 0)))] if kind == "cs" else []
                ends = {"ps": (IN, OUT), "vs": ([("POSITION", 0, 0, 3, 0, 7), ("SV_VertexID", 0, 6, 1, 1, 1), ("SV_InstanceID", 0, 8, 1, 2, 1)],
                                                [("SV_Position", 0, 1, 3, 0, 15), ("SV_ClipDistance", 0, 2, 3, 1, 5), ("COLOR", 0, 0, 3, 2, 15), ("SV_RenderTargetArrayIndex", 0, 4, 1, 3, 2)]), "cs": ((), ())}[kind]
                shaders[f"{kind}_{name}"] = container(kind, DCL + extra + code, *ends)
        bad, done = compare((self.tool, self.files(shaders)))
        self.assertEqual(bad, [])
        self.assertGreater(done, len(shaders) * 2 // 3)

    def test_clip_distance_of_a_pixel_shader(self):
        """a pixel shader names every output of its vertex shader (Halo: Reach): one it does not read is no reason to refuse it"""
        code = DCL + [ins("mov", operand(dxbc.OUTPUT, 0, mask=15), operand(dxbc.INPUT, 1)), ins("ret")]
        ends = lambda used: [("SV_Position", 0, 1, 3, 0, 15), ("TEXCOORD", 0, 0, 3, 1, 15), ("SV_ClipDistance", 0, 2, 3, 2, 15, used), ("SV_CullDistance", 0, 3, 3, 3, 1, 0)]
        jobs = self.files({"named": container("ps", code, ends(0), OUT[:1]), "read": container("ps", code, ends(4), OUT[:1])})
        self.assertEqual(compare((self.tool, jobs)), ([], 1))
        named, read = native(self.tool, jobs)
        self.assertNotIn("a2", named[0])
        self.assertEqual(read, (None, "clip distance read in a pixel shader"))

    def test_signatures_with_a_precision(self):
        """a shader with min16float lists what it takes and gives in ISG1 and OSG1 (Unity's own shaders of menus)"""
        code = DCL + [ins("mov", operand(dxbc.OUTPUT, 0, mask=15), operand(dxbc.INPUT, 1)), ins("ret")]
        jobs = self.files({"plain": container("ps", code, IN, OUT[:1]), "precise": container("ps", code, IN, OUT[:1], True)})
        self.assertEqual(compare((self.tool, jobs)), ([], 2))
        plain, precise = native(self.tool, [(p, "f", None) for p, _, _ in jobs])
        self.assertIn("a1", plain[0])
        self.assertEqual(precise, plain)

    def test_slice_geometry(self):
        v = [ins("mov", operand(dxbc.OUTPUT, 0, mask=15), operand(dxbc.INPUT, k, 0)) for k in range(3)]
        lay = [ins("mov", operand(dxbc.OUTPUT, 1, mask=1), operand(dxbc.INPUT, k, 1, swizzle=(2, 2, 2, 2))) for k in range(3)]
        code = [i for k in range(3) for i in (v[k], lay[k], ins("emit"))] + [ins("ret")]
        ends = [("SV_Position", 0, 1, 3, 0, 15), ("LAYER", 0, 0, 1, 1, 4)]
        gs = container("gs", code, ends, [("SV_Position", 0, 1, 3, 0, 15), ("SV_RenderTargetArrayIndex", 0, 4, 1, 1, 1)])
        other = container("gs", code[:-3], ends, [("SV_Position", 0, 1, 3, 0, 15), ("SV_RenderTargetArrayIndex", 0, 4, 1, 1, 1)])
        vs = container("vs", DCL + [ins("ret")], [("POSITION", 0, 0, 3, 0, 7)], ends)
        a, b, c = [j[0] for j in self.files({"gs": gs, "other": other, "vs": vs})]
        jobs = [(a, "gs", None), (b, "gs2", None), (c, "both", a), (c, "neither", b)]
        self.assertEqual(compare((self.tool, jobs)), ([], 2))

    def test_tessellation(self):
        """hull and domain shaders, and the vertex shader in the form a hull shader needs"""
        for quad in (False, True):
            for points in (False, True):
                with self.subTest(quad=quad, points=points):
                    jobs = self.files(tessellation(quad, points))
                    vs, hs = jobs[0], jobs[1]
                    jobs[0] = (vs[0], "both", hs[0])
                    self.assertEqual(compare((self.tool, jobs)), ([], 4))
        self.assertEqual(native(self.tool, [vs])[0], (None, "vertex shader without a position: made with its hull shader"))
        r, more = random.Random(2), {}
        for k in range(600):      # damaged ones only fail
            d = bytearray(tessellation(k % 2, k % 4 < 2)[("hs", "ds")[k % 3 == 0]])
            for _ in range(r.randint(1, 4)): d[r.randrange(4, len(d))] = r.choice((0, 1, 127, 128, 255, r.randrange(256)))
            more[f"t{k}"] = bytes(d)
        native(self.tool, self.files(more))

    def test_damaged_shaders_only_fail(self):
        """a changed or shortened shader must not read past its end"""
        r, whole, jobs = random.Random(1), container("ps", DCL + [i for c in textures().values() for i in c[:3]][:400], IN, OUT), {}
        for k in range(1500):
            d = bytearray(whole)
            for _ in range(r.randint(1, 4)): d[r.randrange(4, len(d))] = r.choice((0, 1, 127, 128, 255, r.randrange(256)))
            jobs[f"d{k}"] = bytes(d[:r.randrange(len(d))] if k % 3 == 0 else d)
        native(self.tool, self.files(jobs))

    @unittest.skipUnless(os.environ.get("DAISY_DXBC_DIR"), "no folder of shaders")
    def test_real_shaders(self):
        files = sorted(Path(os.environ["DAISY_DXBC_DIR"]).glob("*.dxbc"))
        jobs = [(self.tool, [(f, f.stem, None) for f in files[i:i + 100]]) for i in range(0, len(files), 100)]
        with ProcessPoolExecutor(6) as ex:
            got = list(ex.map(compare, jobs))
        print(f"{sum(d for _, d in got)} of {len(files)} shaders converted")
        self.assertEqual([b for bad, _ in got for b in bad][:5], [])


if __name__ == "__main__":
    unittest.main()
