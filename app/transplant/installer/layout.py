#!/usr/bin/env python3
"""layout.py <mounted disk> <app's name>: how Finder shows the installer's window. Writes its .DS_Store, so that no Finder window
has to open while the disk is made, and nothing asks to control Finder.

A .DS_Store is a file of blocks, each a power of two long, with one tree of records by file name. A few records fit in one leaf."""
import ctypes
from pathlib import Path
import plistlib
import struct
import sys

WIDE, HIGH, ICON = 640, 420, 128
PICTURE = ".background/background.tiff"


def alias(path):
    """The system's own record of where a file is. Finder takes nothing else for a background."""
    cs = ctypes.CDLL("/System/Library/Frameworks/CoreServices.framework/CoreServices")
    ref, handle = (ctypes.c_ubyte * 80)(), ctypes.c_void_p()
    if cs.FSPathMakeRef(str(path).encode(), ref, None) or cs.FSNewAlias(None, ref, ctypes.byref(handle)) or not handle:
        sys.exit(f"macOS made no alias of {path}")
    cs.GetHandleSize.restype, cs.GetHandleSize.argtypes = ctypes.c_long, [ctypes.c_void_p]
    size = cs.GetHandleSize(handle)
    return ctypes.string_at(ctypes.cast(handle, ctypes.POINTER(ctypes.c_void_p))[0], size)


def records(picture, app):
    window = {"ContainerShowSidebar": False, "ShowPathbar": False, "ShowSidebar": False, "ShowStatusBar": False, "ShowTabView": False, "ShowToolbar": False,
              "SidebarWidth": 0, "WindowBounds": f"{{{{240, 200}}, {{{WIDE}, {HIGH + 28}}}}}"}          # with its title bar
    icons = {"viewOptionsVersion": 1, "backgroundType": 2, "backgroundImageAlias": picture, "backgroundColorRed": 1.0, "backgroundColorGreen": 1.0,
             "backgroundColorBlue": 1.0, "iconSize": float(ICON), "textSize": 14.0, "gridSpacing": 100.0, "gridOffsetX": 0.0, "gridOffsetY": 0.0, "arrangeBy": "none",
             "labelOnBottom": True, "showIconPreview": False, "showItemInfo": False, "scrollPositionX": 0.0, "scrollPositionY": 0.0}
    blob = lambda data: b"blob" + struct.pack(">I", len(data)) + data
    pack = lambda value: blob(plistlib.dumps(value, fmt=plistlib.FMT_BINARY))
    at = lambda x, y: blob(struct.pack(">IIII", x, y, 0xFFFFFFFF, 0xFFFF0000))
    return [(".", b"bwsp", pack(window)), (".", b"icvl", b"type" + b"icnv"), (".", b"icvp", pack(icons)), (".", b"vSrn", b"long" + struct.pack(">I", 1)),
            (".background", b"Iloc", at(WIDE // 2, HIGH + 400)), (app, b"Iloc", at(170, 204)), ("Applications", b"Iloc", at(470, 204))]


def store(rows):
    rows = sorted(rows, key=lambda r: (r[0].lower(), r[1]))
    leaf = struct.pack(">II", 0, len(rows)) + b"".join(struct.pack(">I", len(n)) + n.encode("utf-16-be") + key + value for n, key, value in rows)
    if len(leaf) > 4096:
        sys.exit("The window's records do not fit in one block")
    # places count from byte 4 of the file: what the file is at 0, the tree at 32, the list of blocks at 2048, the leaf at 4096
    blocks = [2048 | 11, 32 | 5, 4096 | 12]
    free = {6: [64], 7: [128], 8: [256], 9: [512], 10: [1024], **{n: [1 << n] for n in range(13, 31)}}
    index = struct.pack(">II", len(blocks), 0) + struct.pack(">256I", *blocks, *[0] * (256 - len(blocks))) + struct.pack(">IB4sI", 1, 4, b"DSDB", 1)
    index += b"".join(struct.pack(f">I{len(free.get(n, []))}I", len(free.get(n, [])), *free.get(n, [])) for n in range(32))
    out = bytearray(4 + 8192)
    out[:4] = struct.pack(">I", 1)
    out[4:36] = struct.pack(">4sIII4I", b"Bud1", 2048, 2048, 2048, 0x100C, 0x87, 0x200B, 0)
    out[36:56] = struct.pack(">5I", 2, 0, len(rows), 1, 4096)
    out[4 + 2048:4 + 2048 + len(index)] = index
    out[4 + 4096:4 + 4096 + len(leaf)] = leaf
    return bytes(out)


if __name__ == "__main__":
    disk = Path(sys.argv[1])
    (disk / ".DS_Store").write_bytes(store(records(alias(disk / PICTURE), sys.argv[2])))
