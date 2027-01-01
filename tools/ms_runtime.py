"""Microsoft libraries that a Windows game expects its installer to have put in Windows: which ones a game lacks, and where
they can come from. Nothing in the game folder is changed. survey and look are for 32-bit games. A 64-bit game's libraries are
looked for in tools/libraries64.py, which takes Microsoft's from here (wide=True).

A game's own files import msvcr90.dll, msvcp90.dll or mfc90.dll, and its folder has only the installer (vcredist_x86.exe).
runtime/crt32.c answers for the C runtime, but C++ exceptions, casts between classes and the C++ library are Microsoft's own
code. vcruntime140.dll, the newest, has the first two for every version. The rest is taken out of the installer in the game's
folder. What is in neither place, a build gets from Microsoft (tools/ms_download.py).

D3DX is the same: runtime/d3dx9.m answers for text and a few pictures. A game that asks it for more, such as compiling a shader,
crashes without Microsoft's d3dx9_43.dll. That one loads D3DCompiler_43.dll while it runs."""
import functools
import gzip
import json
import os
from pathlib import Path
import re
import shutil
import struct
import subprocess
import tempfile

import build as daisy_build
import build_ios
import ms_download
import places

HERE = Path(__file__).resolve().parent.parent
YEARS = {"70": "2002", "71": "2003", "80": "2005", "90": "2008", "100": "2010", "110": "2012", "120": "2013", "140": "2015-2022"}
CXX = re.compile(r"^(?:msvc[mp]|mfcm?|atl|vcomp|vcruntime|concrt)(\d{2,3})(?:u|enu|chs|cht|deu|esn|esp|fra|ita|jpn|kor|rus|_\w+)?\.dll$")
INSTALLER = re.compile(r"vc_?redist|vcredist|vc_red", re.I)
WIDE = re.compile(r"x64|amd64|ia64|arm64", re.I)
NOT_X64 = re.compile(r"x86|ia64|arm", re.I)
LATER = re.compile(r"^(?:vcruntime140_|msvcp140_(?:atomic_wait|codecvt_ids))")      # not in the 2015 and 2017 installers
SHARED = "vcruntime140.dll"
SOURCES = "sources.json"
D3DX = re.compile(r"^(?:d3dx9|d3dcompiler)_\d+\.dll$")       # where a game has these, runtime/loader.c uses them before its own
COMPILER = re.compile(rb"d3dcompiler_\d+\.dll", re.I)
DIRECTX = re.compile(r"d3dx|xapofx|xaudio|xactengine|x3daudio|d3dcompiler|xinput")


def product(name, wide=False):
    """The Microsoft download a library belongs to, or ''."""
    if D3DX.match(name):
        return "DirectX End-User Runtimes (June 2010)"
    m = CXX.match(name)
    if not m or m[1] not in YEARS:
        return ""
    return f"Microsoft Visual C++ {'2019 or later' if LATER.match(name) else YEARS[m[1]]} ({'x64' if wide else 'x86'})"


def package(name, wide=False):
    """The key of the download in tools/ms_download.py that has a library, or None."""
    m = CXX.match(name)
    key = ("directx" if D3DX.match(name) else m[1] if m else "", wide)
    return key if key in ms_download.PACKAGES else None


def from_microsoft(names, wide=False):
    """(installer, the names it should have) for libraries that are nowhere else. Nothing outside of a build."""
    wanted = {}
    for name in sorted(names) if ms_download.told else ():
        if key := package(name, wide):
            wanted.setdefault(key, []).append(name)
    for key, those in wanted.items():
        yield ms_download.get(key, product(those[0], wide)), those


def coming(name, wide=False):
    """What a scan says about a library that is not here yet: the next build gets it, or ''."""
    return ms_download.MICROSOFT if package(name, wide) else ""


def kit(wide=False):
    """The folder with the newest of these libraries, which came with this app or with DAISY, if that is installed."""
    if wide:
        return Path(os.environ.get("DAISY_SYS") or places.part("kit/sys"))
    return Path(os.environ.get("DAISY_SYS32") or places.part("kit/sys32"))


def is_library(path, name, wide=False):
    """Whether path is a 32-bit DLL, or a 64-bit one if wide, that calls itself name. Installers give these files other names."""
    from pe2mac.pe64 import PE64
    from pe2mac.rewrite import PE
    try:
        with open(path, "rb") as f:
            if f.read(2) != b"MZ":
                return False
        if wide:
            pe = PE64(str(path))
            return pe.machine == 0x8664 and pe.cstr(struct.unpack_from("<I", pe.img, pe.dirs[0][0] + 12)[0]).lower() == name
        pe = PE(str(path))
        at = pe.off(pe.u32(pe.dirs[0][0] + 12))
        calls = bytes(pe.b[at:at + 64]).split(b"\0")[0].decode("latin1").lower()
        return calls == name or calls == "d3dcompiler.dll" and Path(path).name.lower() == name and D3DX.match(name) is not None     # the oldest lack their number
    except (Exception, SystemExit):      # PE ends the program for a file that is not 32-bit
        return False


def version(path):
    """The version a library has in its resources, as four numbers. Zeros if it has none."""
    b = Path(path).read_bytes()
    at = b.find(b"\xbd\x04\xef\xfe")
    if at < 0 or at + 16 > len(b):
        return (0, 0, 0, 0)
    high, low = struct.unpack_from("<II", b, at + 8)
    return (high >> 16, high & 0xffff, low >> 16, low & 0xffff)


def unpacker():
    return next((p for p in (shutil.which("7zz"), str(places.part("bin/7zz"))) if p and os.path.isfile(p)), None)


def cabinets(path, into):
    """The cabinets inside a file, each as a file of its own. An installer from 2012 on keeps them behind its program."""
    b, out, at = Path(path).read_bytes(), [], -1
    while (at := b.find(b"MSCF\0\0\0\0", at + 1)) >= 0 and len(out) < 40:
        size = struct.unpack_from("<I", b, at + 8)[0] if at + 12 <= len(b) else 0
        if 64 < size <= len(b) - at:
            out.append(into / f"{len(out)}.cab")
            out[-1].write_bytes(b[at:at + size])
            at += size - 1
    return out


def is_cabinet(path):
    """An installer from 2015 on has its cabinets in another one, named a10 and the like."""
    with open(path, "rb") as f:
        return f.read(8) == b"MSCF\0\0\0\0"


def take_out(source, wanted, dest, wide=False):
    """Copy the wanted libraries out of source, one of Microsoft's installers, a cabinet or a DLL, to dest. Returns their names."""
    wanted, dest, got, tool = set(wanted), Path(dest), [], unpacker()

    def keep(path):
        for name in sorted(wanted - set(got)):
            if Path(path).name.lower().find(name[:-4]) >= 0 and is_library(path, name, wide):
                dest.mkdir(parents=True, exist_ok=True)
                part = dest / (name + ".part")
                shutil.copyfile(path, part)
                os.replace(part, dest / name)
                got.append(name)

    def look(path, depth):
        keep(path)
        if depth > 3 or not tool or not wanted - set(got):
            return
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            (tmp / "in").mkdir()
            (tmp / "cabs").mkdir()
            subprocess.run([tool, "x", "-y", "-bd", f"-o{tmp / 'in'}", "--", str(path)], stdin=subprocess.DEVNULL,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=120)
            files = [p for p in (tmp / "in").rglob("*") if p.is_file() and not p.is_symlink()]
            names = [w[:-4] for w in wanted]        # DirectX has more than a hundred cabinets, and the name says what is in one
            files.sort(key=lambda p: (not any(n in p.name.lower() for n in names), not any(re.search(r"_\d+", n) and re.search(r"_\d+", n)[0] in p.name for n in names), p))
            for p in files:
                keep(p)
            inner = [p for p in files if p.suffix.lower() in (".cab", ".msi", ".msm", ".exe") or is_cabinet(p)]
            if depth == 0 or not inner:
                inner += cabinets(path, tmp / "cabs")
            for p in inner:
                if wanted - set(got) and p.stat().st_size < 4 * Path(path).stat().st_size + 1:      # the package of 2005 is larger than its installer
                    look(p, depth + 1)
    if Path(source).suffix.lower() == ".dll":
        keep(source)
    else:
        look(source, 0)
    return got


def installers(folder, wanted=(), wide=False):
    """Microsoft's own installers of these libraries in a game folder, most of which have one. DirectX has a cabinet for each
    library, which is only of use for the wanted ones."""
    out = []
    for root, dirs, names in os.walk(folder):
        dirs.sort()
        for n in sorted(names):
            path = os.path.join(root, n)
            if n.lower().endswith((".exe", ".msi")) and INSTALLER.search(n) and not (NOT_X64 if wide else WIDE).search(n) and os.path.getsize(path) < 100 << 20:
                out.append(Path(path))
            elif not wide and n.lower().endswith("_x86.cab") and any(w[:-4] in n.lower() for w in wanted if D3DX.match(w)):
                out.append(Path(path))
    return out


@functools.lru_cache(maxsize=None)
def d3dx_functions():
    """What runtime/d3dx9*.m and .c have of D3DX."""
    return frozenset(f for path, _ in build_ios.host32(False)
                     for f in re.findall(r"\bNATIVE\(\w+, *(D3D\w+)", Path(path).read_text("utf-8", "replace")))


def answered():
    """(names of libraries that the 32-bit runtime registers functions for, every word in its sources)."""
    libraries, words = set(), set()
    for path, _ in build_ios.host32(False):
        text = Path(path).read_text("utf-8", "replace")
        for more in re.findall(r'#include "([\w./]+\.inc)"', text):
            more = Path(path).parent / more
            text += more.read_text("utf-8", "replace") if more.is_file() else ""
        text = text.lower()
        words.update(re.findall(r"[a-z]\w+", text))
        text = re.sub(r"/\*.*?\*/|//[^\n]*", " ", text, flags=re.S)      # not what a comment mentions
        libraries.update(re.findall(r"^\s*\w+\((\w+)[,)]", text, re.M))
        libraries.update(re.findall(r'"(\w+)(?:\.dll)?"', text))
    return libraries, words


def windows_libraries():
    """Names of libraries that are part of Windows."""
    with gzip.open(HERE / "tools" / "apiargs.json.gz", "rt") as f:
        return {n.lower() for n in json.load(f)}


def origins(folder):
    """{library: where it came from} for a folder that libraries were taken out to."""
    try:
        return json.loads((Path(folder) / SOURCES).read_text())
    except (OSError, ValueError):
        return {}


def note_origin(folder, names, source):
    if names:
        (Path(folder) / SOURCES).write_text(json.dumps({**origins(folder), **dict.fromkeys(names, source)}, indent=1))


def survey(files, own, sources=()):
    """What the files of a game ask for that is neither theirs nor Transplant's.

    files: paths of its translated files. own: names of every library in its folder. sources: folders with libraries that
    were taken out of an installer. Returns (needs, missing, absent):
    needs: libraries of Microsoft's to put in the app, each {name, product, asked_by, path, source}. path is '' for one that is
      in none of the places, and source then says whether a build gets it from Microsoft.
    missing: {name, asked_by} that should have been in the game folder.
    absent: {name, asked_by} of libraries of Windows that Transplant has nothing of."""
    names, asked, beyond = {Path(f).name.lower() for f in files}, {}, set()

    def read(path, who):
        for dll, functions in daisy_build.imported_functions(path).items():
            asked.setdefault(dll, []).append(who)
            if D3DX.match(dll) and not d3dx_functions().issuperset(functions):
                beyond.add(dll)
        if D3DX.match(who):       # it names its compiler, and loads it when it needs it
            for dll in {m.decode().lower() for m in COMPILER.findall(Path(path).read_bytes())} - {who}:
                asked.setdefault(dll, []).append(who)
                beyond.add(dll)
    for f in files:
        read(f, Path(f).name.lower())
    needs, found, queue = [], set(), list(asked)
    folders = [*map(Path, sources), kit()]
    while queue:
        dll = queue.pop(0)
        want = SHARED if daisy_build.crt_family(dll) and dll not in names else dll if (CXX.match(dll) or dll in beyond) and dll not in own else ""
        if dll == "msvcrt.dll" or want in found or want in own or not want:      # msvcrt is Windows's own, and Transplant's
            continue
        found.add(want)
        place = next((p for p in folders if (p / want).is_file()), None)
        path = place and place / want
        needs.append({"name": want, "product": product(want), "asked_by": asked[dll], "path": str(path or ""),
                      "source": coming(want) if not path else "DAISY" if place == kit() else origins(place).get(want, "added")})
        if path:
            before = set(asked)
            read(path, want)
            queue += [d for d in asked if d not in before]
    taken = names | own | {n["name"] for n in needs}
    (libraries, words), windows, missing, absent = answered(), windows_libraries(), [], []
    for dll in sorted(d for d in asked if d not in taken and not daisy_build.crt_family(d) and not d.startswith(("api-ms-", "ext-ms-"))):
        base = dll.rsplit(".", 1)[0]
        if base in windows or DIRECTX.match(dll):       # any mention will do: better silent than wrong
            if not {base, re.sub(r"_\d+$", "", base)} & words:
                absent.append({"name": dll, "asked_by": asked[dll]})
        elif base not in libraries:
            missing.append({"name": dll, "asked_by": asked[dll]})
    return needs, missing, absent


def look(folder, files, own, given, dest):
    """survey, with what the game's own installers have. given: a folder of libraries that the person added. dest: where those
    from the installers go, and are found the next time."""
    done = set()
    while True:
        found = survey(files, own, (given, dest))
        lacking = {n["name"] for n in found[0] if not n["path"]} - done
        if not lacking:
            return found
        done |= lacking       # one that is found can ask for another
        for source in installers(folder, lacking):
            got = take_out(source, lacking, dest)
            note_origin(dest, got, source.relative_to(folder).as_posix())
            lacking -= set(got)
            if not lacking:
                break
        for source, names in from_microsoft(lacking):
            note_origin(dest, take_out(source, names, dest), ms_download.MICROSOFT)


def take_wide(folder, wanted, given, dest):
    """64-bit libraries of Microsoft's: {name: (path, where it came from)} for the ones that were found. One that the person
    added (given) comes first. Else the newest wins, as in Windows: DAISY's, or one from the game's own installers, which goes
    to dest and is found there the next time."""
    lacking = {n for n in wanted if not any(p and (Path(p) / n).is_file() for p in (given, dest))}
    for source in installers(folder, wide=True) if lacking else []:
        got = take_out(source, lacking, dest, True)
        note_origin(dest, got, source.relative_to(folder).as_posix())
        lacking -= set(got)
        if not lacking:
            break
    for source, names in from_microsoft([n for n in lacking if not (kit(True) / n).is_file()], True):
        note_origin(dest, take_out(source, names, dest, True), ms_download.MICROSOFT)
    found = {}
    for name in wanted:
        if given and (Path(given) / name).is_file():
            found[name] = (Path(given) / name, origins(given).get(name, "added"))
            continue
        copies = [p for p in (Path(dest) / name, kit(True) / name) if p.is_file()]
        if copies:
            best = max(copies, key=version)
            found[name] = (best, "DAISY" if best.parent == kit(True) else origins(dest).get(name, "added"))
    return found
