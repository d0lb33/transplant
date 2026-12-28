"""An archive of translated code without its unwind tables.

Nothing unwinds through translated code: its functions jump to each other instead of returning, and a fault in one is taken
back to the program's own registers with __a64rows (runtime/arm64/pinned.h). The tables were 10% of a large 64-bit game's
code. An iPhone has about 5 GB of addresses for a game, and its code is mapped into them as a whole."""
import mmap
import os
import struct

UNWIND = {b"__eh_frame", b"__compact_unwind"}
DEBUG = 0x02000000      # S_ATTR_DEBUG: ld leaves such a section out


def _object(data, at):
    """The names of what is dropped from the Mach-O object at this offset."""
    if data[at:at + 4] != b"\xcf\xfa\xed\xfe":
        return 0
    count, dropped, p = struct.unpack_from("<I", data, at + 16)[0], 0, at + 32
    for _ in range(count):
        kind, size = struct.unpack_from("<II", data, p)
        if kind == 0x19:                            # LC_SEGMENT_64
            for k in range(struct.unpack_from("<I", data, p + 64)[0]):
                s = p + 72 + 80 * k
                if data[s:s + 16].rstrip(b"\0") in UNWIND:
                    data[s:s + 32] = b"__transplant_eh".ljust(16, b"\0") + b"__DWARF".ljust(16, b"\0")
                    struct.pack_into("<I", data, s + 64, DEBUG)
                    dropped += struct.unpack_from("<Q", data, s + 40)[0]
        p += size
    return dropped


def without_unwind(path):
    """Changes an archive that belongs to one build. Never call it for an object: the build cache may share that file."""
    with open(path, "r+b") as f, mmap.mmap(f.fileno(), 0) as data:
        if data[:8] != b"!<arch>\n":
            raise ValueError(f"{path} is not an archive")
        at, dropped = 8, 0
        while at + 60 <= len(data):
            name, size = data[at:at + 16], int(data[at + 48:at + 58])
            own = int(name[3:]) if name.startswith(b"#1/") else 0       # a long name comes before the member
            dropped += _object(data, at + 60 + own)
            at += 60 + size + size % 2
        return dropped
