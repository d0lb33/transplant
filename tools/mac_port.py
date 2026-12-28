"""Mac games: find one in what a person drops, say what stands in its way, and make its package for the Transplant app.

Any arm64 Mac game goes the same way. Nothing here is about one title: tools/mac_image.py turns the game's programs into
libraries for iOS, and macios/kit stands in for the parts of macOS that iOS lacks. A preset in games/mac only chooses
settings, like the ones for Windows games. docs/MAC-GAMES.md has the whole."""
from concurrent.futures import ThreadPoolExecutor
import contextlib
import ctypes
from functools import lru_cache
import hashlib
from itertools import accumulate
import json
import os
from pathlib import Path
import plistlib
import re
import shlex
import shutil
import stat
import struct
import subprocess
import sys
import tempfile
import zipfile

from game_place import Problem
import mac_image
import places

ROOT = Path(__file__).resolve().parents[1]
KIT = ROOT / "macios/kit"
PRESETS = ROOT / "games/mac"
ABI = "-mac2"                       # what the app and game.dylib have to agree on. ios/Library.m has it too
GENERIC = "generic"
SKIP = {".DS_Store", "Icon\r", "_CodeSignature", "__MACOSX"}
ARCHIVES = (".zip", ".dmg")


# ---- finding the game ----------------------------------------------------------------------------------------------

def plist(path):
    try:
        value = plistlib.loads(path.read_bytes())
        return value if isinstance(value, dict) else {}
    except (OSError, ValueError, plistlib.InvalidFileException):
        return {}


def is_macho(path):
    try:
        with open(path, "rb") as f:
            head = f.read(8)
    except OSError:
        return False
    # A Java class starts like a universal file. The count of architectures is small, and a class's version is not
    return head[:4] == mac_image.THIN or (head[:4] in mac_image.FAT and len(head) == 8 and struct.unpack(">I", head[4:])[0] < 20)


def program(path):
    """The architectures of a Mac program, or [] for anything else."""
    if path.is_symlink() or not path.is_file() or not is_macho(path):
        return []
    found = []
    try:
        for arch in mac_image.slices(path):
            if arch in ("arm64", "arm64e", "x86_64"):
                image = mac_image.Image(path, arch)
                if image.kind == mac_image.EXECUTE and image.platform in (None, 1, 6):
                    found.append(arch)
    except (mac_image.Unreadable, struct.error, IndexError):
        return []
    return found


def walk(root, depth):
    """The folders under root, nearest first, without looking into apps."""
    level = [root]
    for _ in range(depth + 1):
        yield from level
        level = [p for d in level for p in sorted(d.iterdir()) if p.is_dir() and not p.is_symlink() and p.suffix != ".app" and not p.name.startswith((".", "__MACOSX"))]


def windows(folder):
    return any(p.suffix.lower() == ".exe" for p in folder.iterdir())


def shared(folder):
    """A folder with more than one game's files in it, such as Downloads. None of it but the game may go along."""
    home = Path.home()
    return folder in (Path("/"), Path("/Applications"), Path("/Users"), Path("/tmp"), Path("/private/tmp"), Path("/Volumes"), home,
                      *(home / n for n in ("Applications", "Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures", "Public")))


def alone(folder, main):
    if shared(folder):
        raise Problem(f"{main.name} is not in a folder of its own, and everything beside it would go along. Put the game and its files in a new folder, then drop that folder.")
    return folder, main


def locate(path):
    """(folder that holds the whole game, the program in it) or None if this is no Mac game."""
    if path.is_file():
        for up in path.parents:             # the program inside an app
            if up.suffix.lower() == ".app" and (up / "Contents").is_dir():
                return up, path
        return alone(path.parent, path) if program(path) else None
    if path.suffix.lower() == ".app" or (path / "Contents/Info.plist").is_file():
        name = plist(path / "Contents/Info.plist").get("CFBundleExecutable")
        folder = path / "Contents/MacOS"
        named = folder / name if isinstance(name, str) and Path(name).name == name else None
        if named and named.is_file() and is_macho(named):
            return path, named
        there = [p for p in folder.iterdir() if program(p)] if folder.is_dir() else []
        if there:                           # the app starts with a script. The biggest program beside it is the game
            return path, max(there, key=lambda p: (p.stat().st_size, p.name))
        if named and named.is_file():
            raise Problem(f"{path.name} starts with a script, and no program for the Mac is beside it.")
        if (path / "Info.plist").is_file():
            raise Problem(f"{path.name} is an app for iPhone or iPad, not for the Mac.")
        raise Problem(f"{path.name} has no program that can be read. Its download may be incomplete.")
    if windows(path):
        return None
    apps, loose = [], []
    for folder in walk(path, 3):
        for p in sorted(folder.iterdir()):
            if p.suffix.lower() == ".app" and p.is_dir():
                apps.append(p)
            elif folder != path and p.suffix.lower() == ".exe":
                return None
            elif len(loose) < 50 and p.is_file() and os.access(p, os.X_OK) and program(p):
                loose.append(p)
    apps = [a for a in apps if not re.search(r"(?i)uninstall|crash|updater|report", a.stem)] or apps
    if len(apps) == 1:
        return locate(apps[0])
    if apps:
        raise Problem("This folder has more than one Mac app: " + ", ".join(a.name for a in apps[:5]) + ". Drop the game's own.")
    if loose:
        # The biggest one: servers and tools beside a game are smaller
        best = max(loose, key=lambda p: p.stat().st_size)
        return alone(path, best)
    return None


def unpack(path, games):
    """Takes a ZIP or a disk image apart beside the other games, once. The archive itself stays as it is."""
    with open(path, "rb") as f:
        digest = hashlib.file_digest(f, "sha256").hexdigest()
    games.mkdir(parents=True, exist_ok=True)
    kept = games / ".unpacked" / digest[:16]
    if kept.is_dir():
        return kept
    kept.parent.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=kept.parent) as tmp:
        out = Path(tmp) / "game"
        if path.suffix.lower() == ".zip":
            try:
                with zipfile.ZipFile(path) as z:
                    names = z.namelist()
                    links = {i.filename.rstrip("/") for i in z.infolist() if stat.S_ISLNK(i.external_attr >> 16)}
                    need = sum(i.file_size for i in z.infolist())
            except zipfile.BadZipFile as e:
                raise Problem(f"{path.name} is not a ZIP that can be read.") from e
            if any(n.startswith("/") or ".." in n.split("/") for n in names) or \
                    (links and any(up in links for n in names for up in accumulate(n.rstrip("/").split("/")[:-1], "{}/{}".format))):
                raise Problem(f"{path.name} has files that would land outside its folder.")
            space(kept.parent, need)
            r = subprocess.run(["/usr/bin/ditto", "-x", "-k", path, out], capture_output=True, text=True)
            if r.returncode:
                raise Problem(f"{path.name} could not be unzipped. Unzip it in the Finder and drop the game itself.")
        else:
            mount = Path(tmp) / "disk"
            mount.mkdir()
            # Without input, an image that asks to agree to a license is refused: that is for the person to read
            r = subprocess.run(["/usr/bin/hdiutil", "attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount, path],
                               stdin=subprocess.DEVNULL, capture_output=True, text=True)
            if r.returncode or not any(mount.iterdir()):
                raise Problem(f"{path.name} could not be opened here. Open it in the Finder and drop the app that is in it.")
            try:
                found = locate(mount)
                if not found:
                    raise Problem(f"{path.name} has no Mac game in it that can be read. If it has an installer, run that and drop the installed app.")
                root = found[0]
                space(kept.parent, sum(f.lstat().st_size for f in root.rglob("*") if not f.is_dir()))
                r = subprocess.run(["/usr/bin/ditto", root, out if root == mount else out / root.name], capture_output=True, text=True)
            finally:
                subprocess.run(["/usr/bin/hdiutil", "detach", "-force", mount], capture_output=True)
            if r.returncode:
                raise Problem(f"The game could not be copied from {path.name}.")
        for link in out.rglob("*"):
            if link.is_symlink() and not inside(link, out.resolve()):
                link.unlink()               # such as the one to Applications
        os.rename(out, kept)
    return kept


def inside(link, root):
    try:
        return link.resolve().is_relative_to(root)
    except (OSError, RuntimeError):         # it leads to itself
        return False


def space(folder, need):
    if shutil.disk_usage(folder).free < need + (1 << 30):
        raise Problem("There is not enough free space on this Mac to unpack the game.")


# ---- presets -------------------------------------------------------------------------------------------------------

@lru_cache
def presets():
    """games/mac/*.json: settings that a game was tested with. They hold no paths, commands or code."""
    found = {}
    for file in sorted(PRESETS.glob("*.json")):
        spec = json.loads(file.read_text())
        unknown = set(spec) - {"title", "bundle", "program", "arguments", "environment", "notes", "engine"}
        if unknown or not isinstance(spec.get("title"), str) or not (spec.get("bundle") or spec.get("program")) or \
                not all(isinstance(a, str) for a in spec.get("arguments", [])) or \
                not all(isinstance(k, str) and isinstance(v, str) and re.fullmatch(r"(?!DYLD_|HOME$)[A-Z][A-Z0-9_]*", k) for k, v in spec.get("environment", {}).items()):
            raise Problem(f"{file.name} is not a usable preset")
        found[file.stem] = spec
    return found


def preset_for(bundle, name):
    for key, spec in presets().items():
        if spec.get("bundle", bundle) == bundle and spec.get("program", name) == name:
            return key, spec
    return GENERIC, {}


# ---- looking at it -------------------------------------------------------------------------------------------------

def binaries(root):
    """Every program and library of the game, by its real place."""
    for folder, dirs, files in os.walk(root):
        dirs[:] = [d for d in dirs if d not in SKIP and not d.endswith(".dSYM")]
        for n in files:
            p = Path(folder) / n
            if n not in SKIP and not p.is_symlink() and is_macho(p):
                yield p


def engine_of(root, names):
    if any(n == "UnityPlayer.dylib" for n in names):
        return "Unity"
    if list(root.glob("Contents/Resources/*.pck")) or any(n.startswith("libgodot") for n in names):
        return "Godot"
    if (root / "Contents/UE4").is_dir() or (root / "Contents/UE").is_dir():
        return "Unreal Engine"
    if any("SDL3" in n for n in names):
        return "SDL3"
    if any("SDL2" in n for n in names):
        return "SDL2"
    return ""


def obstacle(root, names):
    """What a game brings that cannot run on iOS, in a sentence, or ''."""
    if any(n.startswith("libmono") for n in names) and not any(n == "GameAssembly.dylib" for n in names):
        return "This game writes its code while it runs (Mono). iOS does not allow that, so it cannot be ported this way."
    if any(n in ("Electron Framework", "Chromium Embedded Framework", "nwjs Framework") for n in names):
        return "This game runs in a web browser of its own, which needs several programs at once. iOS does not allow that."
    if any(n == "libjvm.dylib" for n in names):
        return "This is a Java game. Java writes its code while the game runs, which iOS does not allow."
    if any(n in ("libcoreclr.dylib", "libclrjit.dylib") for n in names):
        return "This is a .NET game. Its code is made while it runs, which iOS does not allow."
    if any(re.match(r"(wine|libwine|ntdll\.so)", n) for n in names):
        return "This is a Windows game in a wrapper for the Mac. Drop the folder with its .exe instead."
    return ""


def scan(path, games=None, exe=None):
    path = Path(path).expanduser().resolve()
    if not path.exists():
        return None
    if path.is_file() and path.suffix.lower() in ARCHIVES:
        path = unpack(path, games or places.games())
        path = next((p for p in [path] if locate(p)), None)
        if not path:
            raise Problem("There is no Mac game in this archive. For a Windows game, drop its installed folder.")
    if path.is_file() and path.suffix.lower() in (".pkg", ".mpkg"):
        raise Problem("This is an installer. Run it, then drop the installed game.")
    found = locate(path)
    if not found:
        return None
    root, main = found
    if exe and (root / exe).resolve().is_relative_to(root) and program(root / exe):
        main = root / exe                   # what was chosen when the game was added
    archs = program(main)
    if not archs:
        raise Problem(f"{main.name} is not a program for macOS that can be read.")
    exe = main.relative_to(root).as_posix()
    info = plist(root / "Contents/Info.plist")
    bundle = info.get("CFBundleIdentifier") if isinstance(info.get("CFBundleIdentifier"), str) else ""
    title = next((v for v in (info.get("CFBundleDisplayName"), info.get("CFBundleName")) if isinstance(v, str) and v.strip()), "") or \
        (root.stem if root.suffix == ".app" else re.sub(r"[-_]+", " ", main.stem).title())
    key, spec = preset_for(bundle, main.name)
    stop, notes = "", list(spec.get("notes", []))
    arch = "arm64" if "arm64" in archs else "x86_64" if "x86_64" in archs else ""
    if not arch:
        stop = "This program is made for Apple's own arm64e architecture only, which other apps cannot use."
    elif arch == "x86_64":
        notes.append("This game is made for Intel Macs. Transplant translates it, which takes longer to build and to run. A version for Apple silicon is better, if there is one.")
    code = list(binaries(root))
    names = [p.name for p in code]
    if arch == "arm64":
        images, lacking = [], []
        for p in code:
            try:
                (images if arch in mac_image.slices(p) else lacking).append(mac_image.Image(p, arch) if arch in mac_image.slices(p) else p.name)
            except (mac_image.Unreadable, struct.error, IndexError):
                notes.append(f"{p.name} is not a program or library that can be read. It goes along as it is.")
        if lacking:
            notes.append("Left out, because it has no Apple silicon code: " + ", ".join(sorted(lacking)[:6]))
        image = mac_image.Image(main, arch)
        if image.encrypted:
            stop = f"{main.name} is encrypted by its store, so it cannot be converted."
        elif image.entry is None:
            stop = "This program is too old in the way it starts. It needs macOS 10.8 or newer."
        direct = {l for i in images for l, _ in i.links}
        if any("OpenGL.framework" in l for l in direct):
            metal = any("Metal.framework" in l or "MoltenVK" in l for l in direct)
            notes.append("This game can draw with OpenGL, which iOS does not have. " +
                         ("Choose Metal or Vulkan in its settings if it asks." if metal else "It found no other way to draw here, so expect a black screen."))
    stop = stop or obstacle(root, names)
    if any(n.startswith("libsteam_api") for n in names):
        notes.append("This is a Steam version. Steam does not run on iOS, so a game that insists on it will close when it starts.")
    if root.suffix != ".app":
        notes.append(f"Everything in the folder {root.name} goes along with the game.")
    named = plist(root / "Contents/Info.plist").get("CFBundleExecutable")
    if isinstance(named, str) and named != main.name:
        notes.append(f"This app starts with something else than its program. Transplant starts {main.name} itself.")
    size = count = 0
    for folder, _, files in os.walk(root):
        for n in files:
            size += os.lstat(os.path.join(folder, n)).st_size
            count += 1
    return dict(folder=str(root), title=spec.get("title") or title.strip(), exe=exe, bits=64, engine=spec.get("engine") or engine_of(root, names),
                mac_profile=key, mac_arch=arch or "arm64", mac_game=bundle or main.name, count=count, bytes=size, groups=[], stop=stop, preset="" if key == GENERIC else key,
                programs=[dict(exe=exe, why=" ".join(str(info.get("CFBundleShortVersionString", "")).split())[:40])], notes=notes,
                steam=dict(files=[], app_id=0, choices={}),
                suggested=dict(steam="none", launch=shlex.join(spec.get("arguments", [])), touch="keyboard", menu_escape=False))


# ---- making the package --------------------------------------------------------------------------------------------

def run(cmd, log, what):
    r = subprocess.run([str(c) for c in cmd], capture_output=True, text=True, errors="replace")
    log.write(f"$ {' '.join(str(c) for c in cmd)[:400]}\n{r.stdout}{r.stderr}")
    if r.returncode:
        raise Problem(f"{what}. library.log has the details.")
    return r.stdout


def compiler(sdk):
    return ["xcrun", "--sdk", sdk, "clang", "-target", "arm64-apple-ios16.0" + ("-simulator" if sdk == "iphonesimulator" else "")]


def make_kit(sdk, out, log):
    cc = [*compiler(sdk), "-fobjc-arc", "-O2", "-g", "-Wall", "-Wno-deprecated-declarations", "-Wno-arc-performSelector-leaks", "-Wno-undeclared-selector", "-I", KIT]
    sources = sorted([*KIT.glob("*.m"), *KIT.glob("*.c")])
    with ThreadPoolExecutor(os.cpu_count() or 4) as pool:
        list(pool.map(lambda s: run([*cc, "-c", s, "-o", out / (s.stem + ".o")], log, f"{s.name} did not compile"), sources))
    return [out / (s.stem + ".o") for s in sources]


def link_kit(sdk, objects, lib, log, more=((), ())):
    run([*compiler(sdk), "-dynamiclib", *objects, "-install_name", "@rpath/" + mac_image.HOST, "-Wl,-no_adhoc_codesign", "-Wl,-headerpad,0x1000",
         *(f for n in (*mac_image.FRAMEWORKS, *more[0]) for f in ("-Xlinker", "-reexport_framework", "-Xlinker", n)),
         *(f"-Wl,-reexport-l{n}" for n in (*mac_image.LIBRARIES, *more[1])),
         *(f"-Wl,-alias,_OBJC_{k}_$_{ours},_OBJC_{k}_$_{name}" for ours, name in (("KitColor", "NSColor"), ("KitMetalView", "MTKView")) for k in ("CLASS", "METACLASS")), "-o", lib], log, "The Mac library did not link")


class Meaning:
    """What a name of macOS stands for, from this Mac's own copy: code, a string, or other data."""
    def __init__(self):
        self.c = ctypes.CDLL(None)
        self.cf = ctypes.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
        self.objc = ctypes.CDLL("/usr/lib/libobjc.dylib")
        self.cf.CFStringGetCString.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_long, ctypes.c_uint32]
        self.objc.object_getClassName.argtypes, self.objc.object_getClassName.restype = [ctypes.c_void_p], ctypes.c_char_p

    def protection(self, address):
        at, size, depth, info, n = ctypes.c_uint64(address), ctypes.c_uint64(), ctypes.c_uint32(64), (ctypes.c_uint32 * 32)(), ctypes.c_uint32(19)
        r = self.c.mach_vm_region_recurse(ctypes.c_uint32.in_dll(self.c, "mach_task_self_"), ctypes.byref(at), ctypes.byref(size), ctypes.byref(depth), info, ctypes.byref(n))
        return info[0] if r == 0 and at.value <= address < at.value + size.value else 0

    def __call__(self, library, name):
        """("code",), ("text", its value), ("data", bytes), or None if this Mac does not have it either."""
        try:
            address = ctypes.addressof(ctypes.c_char.in_dll(ctypes.CDLL(library), name[1:]))
        except (OSError, ValueError):
            return None
        now = self.protection(address)
        if now & 4:
            return ("code",)
        if not now & 1:
            return None
        raw = ctypes.string_at(address, 16)
        value = struct.unpack("<Q", raw[:8])[0]
        if value > 0x100000000 and value % 8 == 0 and value < 1 << 47 and self.protection(value) & 1:
            first = struct.unpack("<Q", ctypes.string_at(value, 8))[0] & 0x7FFFFFFFFFF8
            if self.protection(first) & 1 and b"String" in (self.objc.object_getClassName(value) or b""):
                text = ctypes.create_string_buffer(1024)
                if self.cf.CFStringGetCString(value, text, 1024, 0x8000100):
                    return ("text", text.value.decode())
            return ("data", bytes(16))
        return ("data", raw)


def stand_ins(missing, called, meaning):
    """Sources for the names that nothing offers. missing: {name: library}. A function answers zero, and a class
    answers zero to every message. Both say so in the log, so a game that needs one names it."""
    asm, objc = [".text"], ['#import "Kit.h"']
    for i, (name, library) in enumerate(sorted(missing.items())):
        if m := re.fullmatch(r"_OBJC_(?:META)?CLASS_\$_(\w+)", name):
            line = f"@interface {m[1]} : KitObject\n@end\n@implementation {m[1]}\n@end"
            if line not in objc:
                objc.append(line)
            continue
        if name.startswith("_OBJC_IVAR_$_"):
            objc.append(f'long kit_v{i} __asm({json.dumps(name)}) = 0;')
            continue
        what = meaning(library, name) or (("code",) if name in called else ("text", name[1:]))
        if what[0] == "text":
            objc.append(f"NSString *const kit_t{i} __asm({json.dumps(name)}) = @{json.dumps(what[1])};")
        elif what[0] == "data":
            objc.append(f"const unsigned char kit_d{i}[16] __asm({json.dumps(name)}) __attribute__((aligned(16))) = {{{', '.join(map(str, what[1]))}}};")
        else:
            label = json.dumps(name)
            asm += [f".globl {label}", ".p2align 2", f"{label}:", "stp x29, x30, [sp, #-16]!", "mov x29, sp", f"adrp x0, Ln{i}@PAGE", f"add x0, x0, Ln{i}@PAGEOFF",
                    "bl _kit_missing", "mov x0, #0", "movi d0, #0", "ldp x29, x30, [sp], #16", "ret", ".cstring", f"Ln{i}: .asciz {json.dumps(name[1:])}", ".text"]
    return "\n".join(asm) + "\n", "\n".join(objc) + "\n"


def within(root, path):
    path = Path(os.path.normpath(path))
    if not path.exists():
        return None
    real = path.resolve()
    return real if real.is_relative_to(root) else None


class Game:
    """The files of a game and how they are linked to each other."""
    def __init__(self, root, exe, arch="arm64"):
        self.arch = arch
        self.root, self.main = root.resolve(), (root / exe).resolve()
        if not self.main.is_relative_to(self.root) or arch not in program(self.main):
            raise Problem("The game's program is not in its folder any more. Add the game again.")
        self.images, self.left = {}, []
        for p in binaries(self.root):
            try:
                image = mac_image.Image(p, arch)
            except mac_image.Unreadable:
                self.left.append(p)
                continue
            if image.platform not in (None, 1, 6) or image.kind not in (mac_image.EXECUTE, mac_image.DYLIB, mac_image.BUNDLE):
                self.left.append(p)
            elif image.kind == mac_image.EXECUTE and p != self.main:
                self.left.append(p)         # iOS starts no other program, so a helper is of no use
            else:
                self.images[p] = image
        self.swift = mac_image.swift_libraries("iphoneos")

    def file(self, image, name):
        """The game's own file that a library name means, or None."""
        here, home = image.path.parent, self.main.parent
        if name.startswith("@executable_path/"):
            return within(self.root, home / name[17:])
        if name.startswith("@loader_path/"):
            return within(self.root, here / name[13:])
        if name.startswith("@rpath/"):
            rest = name[7:]
            for rpath, at in [(r, here) for r in image.rpaths] + [(r, home) for r in self.images[self.main].rpaths] + [("@executable_path/../Frameworks", home)]:
                base = rpath.replace("@loader_path", str(at)).replace("@executable_path", str(home))
                if found := within(self.root, Path(base) / rest):
                    return found
        if name.startswith("@rpath/"):      # by a search path of what loads this one
            for p in sorted(self.images):
                if p.as_posix().endswith("/" + name[7:]):
                    return p
        # A library that was made for one place on its maker's Mac, and is with the game
        for at in (home, home.parent / "Frameworks", here):
            if found := within(self.root, at / Path(name).name):
                return found
        return None

    def link(self, image, up):
        """What replaces a library name in image. up: from its folder to that of game.dylib."""
        def replace(name):
            if name.startswith(mac_image.SYSTEM):
                return name if name in self.swift else f"@loader_path/{up}{mac_image.HOST}"
            found = self.file(image, name)
            if found in self.images:
                return "@loader_path/" + os.path.relpath(found, image.path.parent)
            if Path(name).name in {Path(s).name for s in self.swift}:       # the Swift that came with older games
                return "/usr/lib/swift/" + Path(name).name
            return name
        return replace

    def check(self):
        """Libraries that a game lacks, and nobody has: (whether it cannot start without, what needs it, its name)."""
        first, todo = set(), [self.main]
        while todo:
            if (p := todo.pop()) not in first:
                first.add(p)
                todo += [f for name, weak in self.images[p].links if not weak and (f := self.file(self.images[p], name)) in self.images]
        for image in self.images.values():
            replace = self.link(image, "")
            for name, weak in image.links:
                if not weak and not name.startswith(mac_image.SYSTEM) and self.file(image, name) not in self.images and not replace(name).startswith("/usr/lib/swift/"):
                    yield image.path in first, image.path.name, name


def missing_names(game, offered):
    """{name: library} of what the game takes from macOS and neither iOS nor the kit has."""
    missing, called = {}, set()
    with ThreadPoolExecutor(os.cpu_count() or 4) as pool:
        for image, found in zip(game.images.values(), pool.map(mac_image.Image.imports, game.images.values())):
            by_name = {Path(n).name.split(".")[0]: n for n, _ in image.links}
            # Intel code has names of its own for some functions of the C library (opendir$INODE64). The runtime asks for the plain
            # one (runtime/m64/m64load.c), and a stand-in would be found before it
            plain = (lambda n: n) if game.arch == "arm64" else (lambda n: n if n.startswith("_OBJC_") else n.split("$")[0])
            lacks = {i.name: i for i in found if i.name not in offered and plain(i.name) not in offered and not i.weak}
            if not lacks:
                continue
            for i in lacks.values():
                library = by_name.get(i.library, i.library)
                if library.startswith(mac_image.SYSTEM) and library not in game.swift:
                    missing[i.name] = library
            called |= image.called() & lacks.keys()
    return missing, called


def files(root):
    """(file, name) of everything that goes along, and (name, target) of the links between them."""
    for folder, dirs, names in os.walk(root):
        dirs[:] = sorted(d for d in dirs if d not in SKIP and not d.endswith(".dSYM"))
        for n in [d for d in dirs if (Path(folder) / d).is_symlink()] + sorted(names):
            p = Path(folder) / n
            if n not in SKIP and not n.startswith("._"):
                yield p, p.relative_to(root).as_posix()


def resolve(port):
    root, exe = Path(port["folder"]), port["exe"]
    if not (root / exe).is_file():
        raise Problem(f"The game is not at {root} any more. Put it back or add it again.")
    return root.resolve(), exe


def identity(dest, bundle, program, title):
    """What tells the game from others on a device, where its saves hang on it. A program without an app has its name for that,
    and one that many games share also the title. The port folder keeps it, so a new title does not make it another game."""
    if isinstance(bundle, str) and re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9.-]{0,99}", bundle):
        return bundle
    kept = Path(dest) / "mac-id"
    if kept.is_file():
        return kept.read_text().strip()
    name = program if program.lower() not in ("app", "client", "game", "launcher", "main", "play", "run", "start") else f"{title} {program}"
    words = re.sub(r"[^a-z0-9]+", "-", name.lower()).strip("-")[:60]
    made = places.app_id() + ".mac." + (words if name.isascii() and words else "game-" + hashlib.sha256(name.encode()).hexdigest()[:8])
    kept.write_text(made)
    return made


# What an iPhone has free for the images of a translated game: the addresses that the app holds for a Windows game and gives
# back when a Mac game starts (w64/a64glue.c), below those that it needs itself. (from, how many)
INTEL = {"iphoneos": (0x7040000000, 0x64000000), "iphonesimulator": (0x10000000000, 0x64000000)}


def intel(game, sdk, host, out, log, say):
    """Translates an Intel game with all its libraries to one library for iOS: (the library, what the package says of its images)."""
    sys.path.insert(0, str(ROOT))
    import build_m64
    to, (base, most) = out / "intel", INTEL[sdk]
    to.mkdir()
    extras = [str(p) for p in game.images if p != game.main]
    try:
        with contextlib.redirect_stderr(log):
            made = build_m64.build(str(game.main), str(to), log=lambda line: print(line, file=log, flush=True), extras=extras,
                                   ios=dict(sdk=sdk, target=compiler(sdk)[-1], base=base, room=most, host=str(host),
                                            rpath="@loader_path/" + "../" * (len(game.main.relative_to(game.root).parts) + 1)),
                                   say=lambda part: say("link", 0.3 + 0.2 * part, "Translating the game's Intel code"))
    except SystemExit as e:
        print(e, file=log)
        raise Problem(f"The game's Intel code cannot be translated: {str(e).splitlines()[0][:200]}") from e
    (to / "images").mkdir()
    for k in range(len(made["images"])):
        os.replace(to / ("program.img" if not k else f"program.{k}.img"), to / "images" / f"{k}.img")
    end = max(int(i["base"], 16) + i["size"] for i in made["images"])
    return Path(made["program"]), dict(Base=base, Size=end - base, Folder="Intel")


def build(dest, port, package, cover, say):
    import build_library
    import cxx_kit

    sdk = os.environ.get("TRANSPLANT_LIBRARY_SDK", "iphoneos")
    if sdk not in ("iphoneos", "iphonesimulator"):
        raise Problem("Choose iOS or its simulator for a Mac game.")
    say("start", 0.03, "Reading the Mac game")
    root, exe = resolve(port)
    info = plist(root / "Contents/Info.plist")
    arch = port.get("mac_arch", "arm64")
    game = Game(root, exe, arch)
    key, spec = port["mac_profile"], presets().get(port["mac_profile"], {})
    package.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=package.parent) as tmp, (dest / "library.log").open("w") as log:
        out = Path(tmp)
        print(f"{port['title']}: {len(game.images)} programs and libraries, preset {key}", file=log)
        for p in game.left:
            print(f"left out: {p.relative_to(game.root)}", file=log)
        for needed, user, name in sorted(game.check(), reverse=True):
            print(f"lacks: {user} needs {name}", file=log)
            if needed:
                raise Problem(f"{user} needs {name}, which is not with the game. Install the game completely and add it again.")
        say("host", 0.08, "Building the Mac library for " + ("the simulator" if sdk == "iphonesimulator" else "iPhone and iPad"))
        objects = make_kit(sdk, out, log)
        more = mac_image.also(sdk, {name for i in game.images.values() for name, _ in i.links})
        plain = out / "plain.dylib"
        link_kit(sdk, objects, plain, log)
        say("link", 0.18, "Looking up what the game uses of macOS")
        mine = mac_image.exports(plain)
        missing, called = missing_names(game, mine | mac_image.ios_exports(sdk, *more))
        for name, library in sorted(missing.items()):
            print(f"missing: {name} from {library}", file=log)
        asm, objc = stand_ins(missing, called, Meaning())
        (out / "missing.s").write_text(asm)
        (out / "missing.m").write_text(objc)
        cc = [*compiler(sdk), "-fobjc-arc", "-w", "-I", KIT, "-c"]
        for n in ("missing.s", "missing.m"):
            run([*cc, out / n, "-o", out / (n.replace(".", "_") + ".o")], log, "The stand-ins for missing Mac functions did not compile")
        host = out / mac_image.HOST
        link_kit(sdk, [*objects, out / "missing_s.o", out / "missing_m.o"], host, log, more)
        say("link", 0.3, "Converting the game's programs for iOS")
        top = root.name if root.suffix == ".app" else "Game"
        converted = {}
        for i, (p, image) in enumerate(game.images.items()):
            rel = p.relative_to(game.root)
            to = out / f"code{i}"
            up = "../" * (len(rel.parts) + 1)           # out of the game's folder and of "Mac"
            if arch != "arm64":
                continue
            try:
                mac_image.convert(image, to, sdk == "iphonesimulator", game.link(image, up), up)
            except mac_image.Unreadable as e:
                raise Problem(f"The game cannot be converted: {e}.") from e
            run(["xcrun", "dyld_info", "-validate_only", to], log, f"{p.name} is not a valid library after the conversion")
            converted[p] = to
        entries, images, own = [], None, []         # own: libraries of ours that the game needs besides
        if arch != "arm64":
            to, images = intel(game, sdk, host, out, log, say)
            converted[game.main] = to
            entries += sorted((p, f"Intel/{p.name}") for p in (to.parent / "images").iterdir())
            cxx = to.parent / cxx_kit.LIB
            if cxx.is_file():
                own.append((cxx, f"Intel/{cxx_kit.LIB}"))
            empty = out / "empty"
            empty.touch()
        links = {}
        for p, name in files(game.root):
            if p.is_symlink():
                real = p.resolve()
                if real.exists() and real.is_relative_to(game.root):
                    links[f"Mac/{top}/{name}"] = os.path.relpath(real, p.parent.resolve())
                continue
            if stat.S_ISREG(p.lstat().st_mode) and p not in game.left:
                # An Intel library is in what was made of the program. A game may still look whether its file is there
                entries.append((converted.get(p) or (empty if p in game.images else p), f"Mac/{top}/{name}"))
        identifier = identity(dest, info.get("CFBundleIdentifier"), Path(exe).name, port["title"])
        version = info.get("CFBundleShortVersionString")
        about = dict(CFBundleIdentifier=identifier, CFBundlePackageType="BNDL", CFBundleName=port["title"], CFBundleDisplayName=port["title"],
                     CFBundleShortVersionString=version if isinstance(version, str) else "1.0", CFBundleVersion="1",
                     TransplantABI=build_library.abi() + ABI, TransplantSDK=sdk, DaisyProgram=Path(exe).name,
                     TransplantApp=f"Mac/{top}", TransplantProgram=f"Mac/{top}/{exe}", TransplantLinks=links,
                     TransplantCode=[mac_image.HOST] + [f"Mac/{top}/{p.relative_to(game.root).as_posix()}" for p in converted] + [n for _, n in own],
                     TransplantEnvironment=spec.get("environment", {}), DAISYArguments=shlex.split(port.get("launch", "")))
        if images:
            about["TransplantImages"] = images
        entries += own
        for lib in (host, *converted.values(), *(p for p, _ in own)):
            build_library.unsigned(lib)
        # A build replaces the package. What names its functions stays, under the ID of its Mac library
        uuid = run(["xcrun", "dwarfdump", "--uuid", host], log, "The Mac library has no ID").split()[1]
        symbols = dest / "symbols" / uuid
        symbols.mkdir(parents=True, exist_ok=True)
        run(["xcrun", "dsymutil", host, "-o", symbols / "game.dylib.dSYM"], log, "The Mac library's symbols could not be kept")
        say("package", 0.5, "Packing the game and its files")
        part = out / "part.zip"
        total, done = sum(f.stat().st_size for f, _ in entries) or 1, 0
        space(package.parent, total)
        with zipfile.ZipFile(part, "w", zipfile.ZIP_DEFLATED, compresslevel=3, strict_timestamps=False) as z:
            z.writestr("Info.plist", plistlib.dumps(about))
            z.write(host, mac_image.HOST)
            for file, name in entries:
                z.write(file, name)
                done += file.stat().st_size
                say("package", 0.5 + 0.38 * done / total, "Packing the game and its files")
            if cover:
                z.write(cover, "LauncherArt.jpg")
        say("check", 0.9, "Checking the package")
        with zipfile.ZipFile(part) as z:
            if z.testzip() is not None:
                raise Problem("The game's package did not pass its check. Try again.")
        os.replace(part, package)
        print(f"Built {package.name} for {sdk}, library {uuid}, {len(missing)} stand-ins", file=log)
