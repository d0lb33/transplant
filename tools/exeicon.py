"""exeicon.py <program.exe> <out.icns>: the program's own icon, as a Mac icon.
Reads the largest image of the first icon group in the program's resources (PE32 or PE32+), writes it as a one-image
.ico, and lets the system's image tools (sips, iconutil) make the .icns. Exits 1 with a reason when there is none.
tools/build_ios.py uses it too, and from_picture for a program without an icon."""
import sys; sys.dont_write_bytecode = True
import os, struct, subprocess, tempfile, shutil

def resources(b):
    pe = struct.unpack_from('<I', b, 0x3c)[0]
    if b[pe:pe + 4] != b'PE\0\0': return None
    nsec, osz = struct.unpack_from('<H', b, pe + 6)[0], struct.unpack_from('<H', b, pe + 20)[0]
    opt = pe + 24; dd = 96 if struct.unpack_from('<H', b, opt)[0] == 0x10b else 112   # data directories: PE32 / PE32+
    rva, size = struct.unpack_from('<II', b, opt + dd + 16)
    if not rva: return None
    secs = [struct.unpack_from('<IIII', b, opt + osz + 40 * i + 8) for i in range(nsec)]   # vsize, va, rawsize, rawptr
    def off(r):
        for vs, va, rs, rp in secs:
            if va <= r < va + max(vs, rs): return r - va + rp
        raise ValueError('rva %#x outside the file' % r)
    return off(rva), off

def entries(b, base, at):
    n = sum(struct.unpack_from('<HH', b, at + 12))
    for i in range(n):
        name, ptr = struct.unpack_from('<II', b, at + 16 + 8 * i)
        yield name, ptr

def find(b, base, typ, ident=None):
    """data (rva, size) of the first resource of a type (and id)"""
    for name, ptr in entries(b, base, base):
        if name != typ or not ptr >> 31: continue
        for nm2, p2 in entries(b, base, base + (ptr & 0x7fffffff)):
            if ident is not None and nm2 != ident: continue
            q = base + (p2 & 0x7fffffff)
            if p2 >> 31: q = base + (next(entries(b, base, q))[1] & 0x7fffffff)   # first language
            return struct.unpack_from('<II', b, q)
    return None

def main(exe, out):
    b = open(exe, 'rb').read(); r = resources(b)
    if not r: sys.exit('no resources')
    base, off = r; g = find(b, base, 14)   # RT_GROUP_ICON
    if not g: sys.exit('no icon')
    gd = b[off(g[0]):off(g[0]) + g[1]]; n = struct.unpack_from('<H', gd, 4)[0]
    best = max((struct.unpack_from('<BBBBHHIH', gd, 6 + 14 * i) for i in range(n)), key=lambda e: ((e[0] or 256) * (e[1] or 256), e[5]))
    ic = find(b, base, 3, best[7])        # RT_ICON with that id
    if not ic: sys.exit('icon image missing')
    data = b[off(ic[0]):off(ic[0]) + ic[1]]
    t = tempfile.mkdtemp()
    try:
        ico = os.path.join(t, 'i.ico')
        open(ico, 'wb').write(struct.pack('<HHH', 0, 1, 1) + struct.pack('<BBBBHHII', *best[:6], len(data), 22) + data)
        png = os.path.join(t, 'i.png')
        if subprocess.run(['/usr/bin/sips', '-s', 'format', 'png', ico, '--out', png], capture_output=True).returncode: sys.exit('icon not readable')
        icon_set(png, t, out)
    finally:
        shutil.rmtree(t, ignore_errors=True)

def icon_set(png, t, out):
    st = os.path.join(t, 'i.iconset'); os.mkdir(st)
    for s in (16, 32, 128, 256, 512):
        for k, z in ((1, s), (2, s * 2)):
            nm = 'icon_%dx%d%s.png' % (s, s, '@2x' if k == 2 else '')
            subprocess.run(['/usr/bin/sips', '-z', str(z), str(z), png, '--out', os.path.join(st, nm)], capture_output=True)
    if subprocess.run(['/usr/bin/iconutil', '-c', 'icns', st, '-o', out], capture_output=True).returncode: sys.exit('icon set not made')

def from_picture(picture, out):
    """The middle of a picture, such as a cover, as a Mac icon"""
    r = subprocess.run(['/usr/bin/sips', '-g', 'pixelWidth', '-g', 'pixelHeight', picture], capture_output=True, text=True)
    sizes = [int(w) for w in r.stdout.split() if w.isdigit()]
    if r.returncode or len(sizes) < 2: sys.exit('picture not readable')
    side = str(min(sizes[-2:])); t = tempfile.mkdtemp()
    try:
        png = os.path.join(t, 'i.png')
        if subprocess.run(['/usr/bin/sips', '-c', side, side, '-s', 'format', 'png', picture, '--out', png], capture_output=True).returncode: sys.exit('picture not readable')
        icon_set(png, t, out)
    finally:
        shutil.rmtree(t, ignore_errors=True)

if __name__ == '__main__':
    main(sys.argv[1], sys.argv[2])
