"""Static decoder for the WUS0/WUS1 PE32+ compression layout.

Only the supported AMD64 stub and embedded PE tables are understood.
Never run code from the input. All offsets refer to the mapped image.
"""
import struct


def u32(b, i):
    return int.from_bytes(b[i:i + 4], "little")


def s32(b, i):
    return int.from_bytes(b[i:i + 4], "little", signed=True)


def depack(mem, src, dst):
    """Decode the LZ stream, including overlapping matches and repeated distances."""
    bits, remaining, out, distance = 0, 0, dst, 1

    def bit():
        nonlocal src, bits, remaining
        if not remaining:
            bits = struct.unpack_from("<I", mem, src)[0]
            remaining = 32
            src += 4
        remaining -= 1
        return (bits >> remaining) & 1

    while True:
        if bit():
            mem[out] = mem[src]
            out += 1
            src += 1
            continue
        code = 1
        while True:
            code = ((code << 1) | bit()) & 0xffffffff
            if bit():
                break
            code = (((code - 1) << 1) | bit()) & 0xffffffff
        if code < 3:
            short = bit()
        else:
            word = (((code - 3) << 8) | mem[src]) & 0xffffffff
            src += 1
            if word == 0xffffffff:
                return out, src
            short = not (word & 1)
            distance = (word >> 1) + 1
        if short:
            length = bit()
        elif bit():
            length = 2 + bit()
        else:
            length = 1
            while True:
                length = (length << 1) | bit()
                require(length <= len(mem), "invalid match length")
                if bit():
                    break
            length += 2
        length += 2 + (distance > 0x500)
        require(distance <= out - dst and length <= len(mem) - out, "invalid match range")
        while length:
            n = min(length, distance)
            mem[out:out + n] = mem[out - distance:out - distance + n]
            out += n
            length -= n


def bcj_filter(mem, base, length, marker=0x3d):
    """Turns the stored form of the operands after E8/E9 (and 0F 8x) back into relative offsets."""
    rsi = base
    rbx = base
    rcx = base + length - 3
    dl = marker
    state = "top"
    al = 0
    while True:
        if state == "top":
            if rsi >= rcx:
                return
            al = mem[rsi]; rsi += 1
            state = "check1"
        elif state == "check1":
            state = "convert" if ((al - 0xe8) & 0xff) <= 1 else "scan2"
        elif state == "scan2":
            if rsi >= rcx:
                return
            al = mem[rsi]; rsi += 1
            state = "check80"
        elif state == "check80":
            state = "convert" if 0x80 <= al <= 0x8f and mem[rsi - 2] == 0x0f else "check1"
        else:                                       # convert
            if rsi >= rcx:
                return
            save = rsi
            eax = u32(mem, rsi); rsi += 4
            if (eax & 0xff) != dl:                  # sub al, dl ; jne
                rsi = save
                al = mem[rsi]; rsi += 1
                state = "check80"
            else:
                eax &= 0xffffff00                   # al becomes 0
                eax = int.from_bytes(eax.to_bytes(4, "little"), "big")      # bswap eax
                eax = (eax - save + rbx) & 0xffffffff
                mem[save:save + 4] = eax.to_bytes(4, "little")
                state = "top"


# --------------------------------------------------------------------------------------------------
# PE plumbing
# --------------------------------------------------------------------------------------------------
def require(condition, message):
    if not condition:
        raise ValueError(message)


def span(buf, pos, size):
    require(0 <= pos <= len(buf) and 0 <= size <= len(buf) - pos, "invalid PE range")
    return memoryview(buf)[pos:pos + size]


def headers(data, pe):
    require(span(data, pe, 6) == b"PE\0\0\x64\x86", "expected an AMD64 PE")
    nsec = struct.unpack_from("<H", data, pe + 6)[0]
    optsz = struct.unpack_from("<H", data, pe + 20)[0]
    opt = pe + 24
    require(optsz >= 240 and data[opt:opt + 2] == b"\x0b\x02" and u32(data, opt + 108) >= 16,
            "expected PE32+ directories")
    size_image, size_headers = struct.unpack_from("<II", data, opt + 56)
    so = opt + optsz
    require(0 < nsec <= 96 and so + nsec * 40 <= size_headers <= size_image <= 256 << 20,
            "unsupported PE dimensions")
    secs = []
    for i in range(nsec):
        q = so + i * 40
        name = data[q:q + 8].split(b"\0")[0].decode("latin-1")
        vs, va, rs, rp = struct.unpack_from("<IIII", data, q + 8)
        require(size_headers <= va and va + max(vs, rs) <= size_image, "section outside image")
        require(not rs or size_headers <= rp <= size_image - rs, "invalid raw section range")
        secs.append(dict(hdr=q, name=name, va=va, vs=vs, rs=rs, rp=rp, chars=u32(data, q + 36)))
    return dict(pe=pe, opt=opt, optsz=optsz, so=so, nsec=nsec,
                size_image=size_image, size_headers=size_headers, secs=secs)


def map_image(data):
    require(data[:2] == b"MZ", "not a PE file")
    h = headers(data, u32(data, 0x3c))
    img = bytearray(h["size_image"])
    img[:h["size_headers"]] = span(data, 0, h["size_headers"])
    for sec in h["secs"]:
        span(img, sec["va"], sec["rs"])[:] = span(data, sec["rp"], sec["rs"])
    return img, h


def directory(img, opt, index):
    return struct.unpack_from("<II", img, opt + 112 + 8 * index)


def filter_code(img, ep, dst, end):
    # The marker is the immediate of mov dl, imm8. It varies by image.
    pos = ep + 0x136
    require(img[pos:pos + 10] == bytes.fromhex("4889f7564889f748c7c6") and img[pos + 14] == 0xb2,
            "unrecognized branch filter")
    length = u32(img, pos + 10)
    require(0 < length <= end - dst, "invalid branch filter length")
    bcj_filter(img, dst, length, img[pos + 15])


def tables(img, ep, dst, end):
    # The stub walks the compact imports, then the relocation deltas.
    require(img[ep + 0x18f:ep + 0x192] == bytes.fromhex("488dbe") and
            img[ep + 0x19f:ep + 0x1a3] == bytes.fromhex("488d8c30"), "unknown import stub")
    pos = dst + s32(img, ep + 0x192)
    names = dst + s32(img, ep + 0x1a3)
    require(dst <= pos < end and 0 <= names < len(img), "invalid import offsets")
    imports = []
    while u32(img, pos):
        name = names + u32(img, pos)
        dll = bytes(img[name:img.index(0, name)])
        iat = dst + u32(img, pos + 4)
        pos += 8
        symbols = []
        while img[pos]:
            kind = img[pos]
            pos += 1
            if kind >= 128:
                symbols.append(struct.unpack_from("<H", img, pos)[0])
                pos += 2
            else:
                require(kind == 1, "unsupported import encoding")
                stop = img.index(0, pos, end)
                symbols.append(bytes(img[pos:stop]))
                pos = stop + 1
        imports.append((dll, iat, symbols))
        pos += 1
    pos += 4
    relocs = []
    site = dst - 4
    while img[pos]:
        delta = img[pos]
        pos += 1
        if delta > 0xef:
            delta = ((delta & 15) << 16) | struct.unpack_from("<H", img, pos)[0]
            pos += 2
            if not delta:
                delta = u32(img, pos)
                pos += 4
        require(delta > 0 and dst <= site + delta <= end - 8, "invalid relocation delta")
        site += delta
        relocs.append(site)
    return imports, relocs, pos + 1


def restore_imports(img, opt, imports):
    # The IAT still has the original hint/name RVAs and ordinals. Use it as
    # the lookup table too (OriginalFirstThunk == 0), as Windows permits.
    desc, size = directory(img, opt, 1)
    start, extent = directory(img, opt, 12)
    if not size and not imports:
        return
    require(size == 20 * (len(imports) + 1), "import descriptor count mismatch")
    span(img, desc, size)
    for dll, iat, symbols in imports:
        require(start <= iat and iat + 8 * (len(symbols) + 1) <= start + extent, "bad IAT range")
        name = u32(img, desc + 12)
        require(name and dll, "missing DLL name")
        span(img, name, len(dll) + 1)[:] = dll + b"\0"
        struct.pack_into("<5I", img, desc, 0, 0, 0, name, iat)
        desc += 20
        for i, symbol in enumerate(symbols):
            thunk = struct.unpack_from("<Q", img, iat + 8 * i)[0]
            if isinstance(symbol, int):
                require(thunk == (1 << 63) | symbol, "import ordinal mismatch")
            else:
                require(thunk > 0 and symbol, "missing import name")
                span(img, thunk, len(symbol) + 3)[:] = b"\0\0" + symbol + b"\0"
        require(not any(span(img, iat + 8 * len(symbols), 8)), "unterminated import table")
    require(not any(span(img, desc, 20)), "unterminated import descriptors")


def restore_relocs(img, opt, dst, sites):
    # Materialize the original pointers for the preferred base. The PE
    # loader adds the slide later using the reconstructed DIR64 blocks.
    base = struct.unpack_from("<Q", img, opt + 24)[0]
    pages = {}
    for site in sites:
        rva = dst + struct.unpack_from(">Q", img, site)[0]
        require(rva < len(img), "relocation target outside original image")
        struct.pack_into("<Q", img, site, base + rva)
        pages.setdefault(site & ~4095, []).append(0xa000 | (site & 4095))
    pos, length = directory(img, opt, 5)
    blocks = bytearray()
    for page, entries in pages.items():
        if len(entries) % 2:
            entries.append(0)
        blocks.extend(struct.pack("<II", page, 8 + 2 * len(entries)))
        blocks.extend(struct.pack(f"<{len(entries)}H", *entries))
    require(len(blocks) == length, "relocation directory size mismatch")
    span(img, pos, length)[:] = blocks


def restore_exports(img, opt, packed):
    src, size = directory(packed, opt, 0)
    dest, length = directory(img, opt, 0)
    if not size and not length:
        return
    require(size == length and length >= 40, "export directory size mismatch")
    span(img, dest, size)[:] = span(packed, src, size)

    def move(field, count=1):
        old = u32(img, field)
        require(src <= old and old + count <= src + size, "invalid export RVA")
        new = dest + old - src
        struct.pack_into("<I", img, field, new)
        return new

    move(dest + 12)
    functions, names = struct.unpack_from("<II", img, dest + 20)
    eat = move(dest + 28, 4 * functions)
    strings = move(dest + 32, 4 * names)
    ordinals = move(dest + 36, 2 * names)
    for i in range(names):
        move(strings + 4 * i)
        require(struct.unpack_from("<H", img, ordinals + 2 * i)[0] < functions, "invalid export ordinal")
    for i in range(functions):
        field = eat + 4 * i
        if src <= u32(img, field) < src + size:  # forwarded export string
            move(field)
        else:
            require(u32(img, field) < len(img), "export outside image")


def restore_resources(img, opt, packed):
    src, size = directory(packed, opt, 2)
    dest, length = directory(img, opt, 2)
    if not length:
        return
    tree = span(packed, src, size)
    target = span(img, dest, length)
    pending, seen = [0], set()
    while pending:
        pos = pending.pop()
        require(pos not in seen, "repeated resource directory")
        seen.add(pos)
        count = sum(struct.unpack_from("<HH", tree, pos + 12))
        n = 16 + 8 * count
        span(target, pos, n)[:] = span(tree, pos, n)
        for j in range(count):
            name, offset = struct.unpack_from("<II", tree, pos + 16 + j * 8)
            if name >> 31:
                start = name & 0x7fffffff
                n = 2 + 2 * struct.unpack_from("<H", tree, start)[0]
                span(target, start, n)[:] = span(tree, start, n)
            if offset >> 31:
                pending.append(offset & 0x7fffffff)
                continue
            # Moved payloads have the original RVA immediately before them.
            data, count_bytes = struct.unpack_from("<II", tree, offset)
            span(target, offset, 16)[:] = span(tree, offset, 16)
            if src <= data < src + size:
                require(data >= src + 4, "missing original resource RVA")
                original = u32(packed, data - 4)
                span(target, original - dest, count_bytes)[:] = span(tree, data - src, count_bytes)
                struct.pack_into("<I", target, offset, original)


def unpack(data):
    packed, outer = map_image(data)
    opt = outer["opt"]
    require([s["name"] for s in outer["secs"][:2]] == ["WUS0", "WUS1"], "unsupported WUS sections")
    ep = u32(packed, opt + 16)
    require(packed[ep:ep + 15] == bytes.fromhex("48894c240848895424104c89442418"),
            "this does not look like the WUS packer stub")
    src = ep + 0x23 + s32(packed, ep + 0x1f)
    dst = src + s32(packed, ep + 0x26)
    require(outer["size_headers"] <= dst < src < ep, "invalid packed stream positions")
    end, consumed = depack(packed, src, dst)
    require(dst < end <= consumed <= ep, "invalid decompressed range")
    filter_code(packed, ep, dst, end)
    imports, relocs, original = tables(packed, ep, dst, end)

    # The uncompressed stream ends with the original PE header and section
    # table. Keep the DOS stub and discard the packer's section layout.
    pe = outer["pe"]
    header_size = 24 + struct.unpack_from("<H", packed, original + 20)[0]
    header_size += 40 * struct.unpack_from("<H", packed, original + 6)[0]
    require(original + header_size <= end and pe + header_size <= dst, "invalid embedded header")
    img = packed[:original]
    img[pe:pe + header_size] = span(packed, original, header_size)
    h = headers(img, pe)
    require(h["size_image"] <= original and h["size_headers"] <= dst, "invalid original layout")
    del img[h["size_image"]:]
    img[pe + header_size:h["size_headers"]] = bytes(h["size_headers"] - pe - header_size)
    opt = h["opt"]
    oep = u32(img, opt + 16)
    k = packed.find(bytes.fromhex("488b4c2408e9"), ep, ep + 0x400)
    require(k >= 0 and k + 10 + s32(packed, k + 6) == oep, "entry point mismatch")
    require(any(sec["chars"] & 0x20000000 and sec["va"] <= oep < sec["va"] + sec["rs"]
                for sec in h["secs"]), "entry point outside executable sections")
    restore_imports(img, opt, imports)
    restore_relocs(img, opt, dst, relocs)
    restore_exports(img, opt, packed)
    restore_resources(img, opt, packed)
    # Neither the file checksum nor the signature of the packed file applies.
    struct.pack_into("<I", img, opt + 64, 0)
    struct.pack_into("<II", img, opt + 112 + 8 * 4, 0, 0)
    h["stub"] = ep
    return img, h, oep


def rebuild(img, h, oep):
    """Write the original file layout, leaving virtual zero-fill off disk."""
    require(u32(img, h["opt"] + 16) == oep, "unexpected entry point")
    out = bytearray(max(s["rp"] + s["rs"] for s in h["secs"] if s["rs"]))
    out[:h["size_headers"]] = img[:h["size_headers"]]
    for sec in h["secs"]:
        span(out, sec["rp"], sec["rs"])[:] = span(img, sec["va"], sec["rs"])
    require(map_image(out)[0] == img, "original file layout cannot represent the restored image")
    return bytes(out)
