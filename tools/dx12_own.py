"""A root signature made from a shader's own list of what it uses.

A Direct3D 12 shader is converted for a root signature, and a game usually makes that one while it runs. Here every resource
gets a place of its own, in the order of the shader's list: 8 bytes each. The app puts the game's arguments in that order
(w64/d3d12_own.h), so that a shader found in the game's files is converted once and fits any root signature that has its
resources."""
from pathlib import Path
import struct
import subprocess
import tempfile

KINDS = {0: "ps", 1: "vs", 5: "cs", 13: "ms", 14: "as"}
CLASS = {1: "s", 2: "b", 3: "t", 4: "t", 5: "t", 6: "u", 7: "u", 8: "u", 9: "u"}      # PSVResourceType
RANGE = {"t": 0, "u": 1, "b": 2, "s": 3}
MOST = 96                      # places: the app keeps 768 bytes


def parts(data):
    """The parts of a shader container, or None."""
    if len(data) < 36 or data[:4] != b"DXBC":
        return None
    size, count = struct.unpack_from("<II", data, 24)
    if not 1 <= count <= 64 or not 32 + 4*count <= size <= len(data):
        return None
    out = {}
    for at in struct.unpack_from(f"<{count}I", data, 32):
        if not 32 + 4*count <= at <= size - 8:
            return None
        tag, length = struct.unpack_from("<4sI", data, at)
        if length > size - at - 8:
            return None
        out[tag] = data[at + 8:at + 8 + length]
    return out


def older(data):
    """The stage of a whole shader in the bytecode of shader model 5 or before (DXBC), numbered as in DXIL, or None. Direct3D 12 takes
    that too, and Apple's converter does not."""
    p = parts(data)
    code = p and b"DXIL" not in p and (p.get(b"SHEX") or p.get(b"SHDR"))
    return struct.unpack_from("<H", code, 2)[0] if code and len(code) >= 4 else None


def modern(data, env):
    """The same shader as DXIL, by Microsoft's dxbc2dxil, or None. Its registers and spaces stay as they are."""
    env = {k: v for k, v in env.items() if k != "DYLD_INSERT_LIBRARIES"}        # that is for Apple's converter
    with tempfile.TemporaryDirectory() as tmp:
        old, new = Path(tmp) / "old", Path(tmp) / "new"
        old.write_bytes(data)
        try:
            subprocess.run([env["DAISY_DXBC2DXIL"], old, new], env=env, check=True, capture_output=True, timeout=60)
            made = new.read_bytes()
        except (OSError, subprocess.SubprocessError):
            return None
    return made if b"DXIL" in (parts(made) or {}) else None


def places(data):
    """(stage, [(class, first register, space, how many)]) of a DXIL shader. None when it cannot be known."""
    p = parts(data)
    if not p or len(p.get(b"DXIL", b"")) < 24 or b"PSV0" not in p:
        return None
    kind = KINDS.get(struct.unpack_from("<H", p[b"DXIL"], 2)[0])
    psv = p[b"PSV0"]
    if not kind or len(psv) < 8:
        return None
    at = 4 + struct.unpack_from("<I", psv)[0]
    if at + 4 > len(psv):
        return None
    count = struct.unpack_from("<I", psv, at)[0]
    if not count:
        return kind, []
    if count > MOST or at + 8 > len(psv):
        return None
    width = struct.unpack_from("<I", psv, at + 4)[0]
    if width < 16 or at + 8 + width*count > len(psv):
        return None
    out = []
    for i in range(count):
        type_, space, low, high = struct.unpack_from("<4I", psv, at + 8 + width*i)
        if type_ not in CLASS or high < low:
            return None
        out.append((CLASS[type_], low, space, 0xffffffff if high == 0xffffffff else high - low + 1))
    return kind, out


def root(found):
    """The serialized root signature (version 1.0) with one parameter for each place."""
    head = 24 + 12*len(found)
    table, body = b"", b""
    for class_, low, space, count in found:
        at = head + len(body)
        if class_ == "b" and count == 1:
            table += struct.pack("<3I", 2, 0, at)
            body += struct.pack("<2I", low, space)
        else:
            table += struct.pack("<3I", 0, 0, at)
            body += struct.pack("<2I5I", 1, at + 8, RANGE[class_], count, low, space, 0)
    flags = 1 | 0x400 | 0x800      # vertex layouts, and heaps that a shader indexes itself
    rts = struct.pack("<6I", 1, len(found), 24, 0, head + len(body), flags) + table + body
    size = 44 + len(rts)
    return struct.pack("<4s16xIIII", b"DXBC", 1, size, 1, 36) + struct.pack("<4sI", b"RTS0", len(rts)) + rts
