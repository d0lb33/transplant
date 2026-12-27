"""Desktop intake and build coordination for reviewed Apple silicon ports.

Only the checkout's private registry supplies profiles. Never look for build
instructions in dropped games. Pin both the executable and archive versions.
"""
from contextlib import redirect_stdout
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import struct
import subprocess
import tempfile
import zipfile

from game_place import Problem

ROOT = Path(__file__).resolve().parents[1]
REGISTRY = ROOT / "private/mac-ios.json"


def digest(path):
    with path.open("rb") as source:
        return hashlib.file_digest(source, "sha256").hexdigest()


def profiles():
    if not REGISTRY.is_file():
        return {}
    found = {}
    for key in json.loads(REGISTRY.read_bytes()):
        if not isinstance(key, str) or not re.fullmatch("[a-z0-9-]+", key):
            raise Problem("Invalid Apple silicon profile name")
        directory = REGISTRY.parent / "games" / key / "work/mac-ios"
        if not (directory / "profile.json").is_file():
            continue
        spec = json.loads((directory / "profile.json").read_bytes())
        found[key] = (directory.resolve(), spec)
    return found


def inside(root, relative):
    path = (root / relative).resolve()
    if not path.is_relative_to(root.resolve()):
        raise Problem(f"File outside the selected game or profile: {relative}")
    return path


def unpack(path, profile, spec):
    # Only a known distribution may be unpacked. Keep a complete baseline,
    # outside the port folder, even if the library entry is later removed.
    root = profile.parent / "imports"
    root.mkdir(exist_ok=True)
    dest = root / spec["archive"]
    if not dest.exists():
        tool = next((p for p in ("/opt/homebrew/bin/7zz", "/usr/local/bin/7zz") if Path(p).is_file()), None)
        if not tool:
            raise Problem("Extract the archive first and drop the game folder or Mac app.")
        with tempfile.TemporaryDirectory(dir=root) as tmp:
            saved = Path(tmp) / path.name
            shutil.copyfile(path, saved)
            if digest(saved) != spec["archive"]:
                raise Problem("The archive changed while it was copied. Try again.")
            result = subprocess.run([tool, "x", "-y", "-o" + str(Path(tmp) / "game"), "--", saved],
                                    stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
            if result.returncode:
                raise Problem("Could not extract this Mac game. Drop the extracted game instead.")
            os.rename(Path(tmp) / "game", dest)
    return inside(dest, spec["root"])


def inspect_game(root, exe, spec):
    binary = inside(root, exe)
    if not binary.is_file() or digest(binary) != spec["sha256"]:
        raise Problem(f"This Mac build of {spec['title']} is unsupported. Use {spec['edition']}.")
    for item in spec.get("required", []):
        if not inside(root, item).is_file():
            raise Problem(f"Missing {item}. Drop the complete Mac game folder.")
    return binary


def identify(path):
    path = Path(path).expanduser().resolve()
    if not path.exists():
        return None
    suffix = path.suffix.lower()
    archive = path.is_file() and suffix in (".zip", ".dmg")
    if path.is_file() and suffix == ".exe":
        return None
    if path.is_dir() and suffix != ".app" and any(p.suffix.lower() == ".exe" for p in path.iterdir()):
        return None
    known = profiles()
    if archive:
        checksum = digest(path)
        for directory, spec in known.values():
            if spec.get("archive") == checksum:
                path = unpack(path, directory, spec)
                break
        else:
            raise Problem("No matching Apple silicon profile for this archive. Drop the extracted game folder or Mac app.")
    if path.is_dir() and path.suffix.lower() != ".app":
        for key, (_, spec) in known.items():
            name = spec["exe"]
            if "/" not in name and (path / name).is_file():
                return path, key, spec
        apps = [p for p in path.glob("*.app") if (p / "Contents/Info.plist").is_file()]
        if len(apps) != 1:
            return None
        path = inside(path, apps[0].name)
    if path.is_file():
        for key, (_, spec) in known.items():
            if path.name == spec["exe"]:
                return path.parent, key, spec
        if path.parent.name == "MacOS" and path.parent.parent.name == "Contents":
            path = path.parent.parent.parent
        else:
            return None
    if path.suffix.lower() != ".app":
        return None
    try:
        name = plistlib.loads(inside(path, "Contents/Info.plist").read_bytes())["CFBundleExecutable"]
    except (KeyError, OSError, ValueError, plistlib.InvalidFileException) as exc:
        raise Problem("Cannot read this Mac app's executable name.") from exc
    if not isinstance(name, str) or Path(name).name != name:
        raise Problem("Invalid Mac executable name.")
    for key, (_, spec) in known.items():
        if spec["exe"] == "Contents/MacOS/" + name:
            return path, key, spec
    raise Problem("This Mac app has no experimental Apple silicon profile in this checkout.")


def scan(path):
    game = identify(path)
    if not game:
        return None
    root, key, spec = game
    exe = spec["exe"]
    inspect_game(root, exe, spec)
    size = count = 0
    for directory, _, files in os.walk(root):
        for name in files:
            size += (Path(directory) / name).lstat().st_size
            count += 1
    return dict(folder=str(root), title=spec["title"], exe=exe, bits=64, engine=spec["engine"],
                mac_profile=key, count=count, bytes=size, groups=[], stop="", preset="",
                programs=[dict(exe=exe, why=spec["edition"])], notes=spec["notes"],
                steam=dict(files=[], app_id=0, choices={}),
                suggested=dict(steam="none", launch="", touch="keyboard", menu_escape=False))


def resolve(port):
    key = port["mac_profile"]
    profile = profiles().get(key)
    if not profile:
        raise Problem("The private Apple silicon profile is missing. Restore it and try again.")
    directory, spec = profile
    if spec["exe"] != port["exe"]:
        raise Problem("The selected executable differs from its Mac profile. Add the game again.")
    root = Path(port["folder"]).resolve()
    return directory, spec, root, inspect_game(root, port["exe"], spec)


def adapt(body, edits):
    """Only apply reviewed changes at matching instructions, leaving room for signing."""
    header = 32 + struct.unpack_from("<I", body, 20)[0] + 128
    for offset, before, after in edits:
        if offset < header or offset % 4 or offset + 4 > len(body) or struct.unpack_from("<I", body, offset)[0] != before:
            raise Problem("The converted game no longer matches its Apple silicon profile.")
        struct.pack_into("<I", body, offset, after)


def make_adapter(directory, spec, sdk, out, log):
    from build_mac_ios import FRAMEWORKS

    target = "arm64-apple-ios18.0" + ("-simulator" if sdk == "iphonesimulator" else "")
    cc = ["xcrun", "--sdk", sdk, "clang", "-target", target, "-O2", "-g", "-fobjc-arc", "-Wall", "-Werror"]
    if spec["host"] == "sdl":
        sdl = directory.parent / ("sdl-" + sdk)
        if not (sdl / "libSDL2.a").is_file():
            raise Problem(f"Build SDL2 for {sdk} in the game's work folder first.")
        sources = ["-DTRANSPLANT_PACKAGE", "-I", sdl / "include-config-release/SDL2", "-I", sdl / "include/SDL2",
                   ROOT / "macios/Host.m", "-Xlinker", "-force_load", "-Xlinker", sdl / "libSDL2.a"]
    elif spec["host"] == "window":
        sources = [directory / "desktop.m", directory / "entry.m"]
    else:
        raise Problem("Unknown Apple silicon window adapter.")
    lib = out / "game.dylib"
    subprocess.run([*cc, "-dynamiclib", *sources, "-install_name", "@rpath/game.dylib", "-Wl,-no_adhoc_codesign",
                    "-Wl,-headerpad,0x1000", "-lc++", "-liconv",
                    *(part for framework in FRAMEWORKS for part in ("-framework", framework)), "-o", lib],
                   check=True, stdout=log, stderr=log)
    return lib


def resources(root, spec):
    for item in spec.get("resources", []):
        path = inside(root, item)
        if path != root / item or not path.exists():
            raise Problem(f"Missing Mac resource: {item}")
        for file in sorted(path.rglob("*")) if path.is_dir() else [path]:
            if file.is_symlink():
                raise Problem(f"Mac resources cannot contain links: {file.name}")
            if file.is_file() and file.name != ".DS_Store" and not file.name.startswith("._"):
                yield file, file.relative_to(root).as_posix()


def build(dest, port, package, cover, say):
    import build_library
    import mac_game

    sdk = os.environ.get("TRANSPLANT_LIBRARY_SDK", "iphoneos")
    if sdk not in ("iphoneos", "iphonesimulator"):
        raise Problem("Choose iOS or its simulator for an Apple silicon game.")
    say("start", 0.04, "Checking the Apple silicon game and its version")
    directory, spec, root, binary = resolve(port)
    package.parent.mkdir(parents=True, exist_ok=True)
    info = dict(CFBundleIdentifier=spec["bundle"], CFBundlePackageType="BNDL", CFBundleName=port["title"],
                CFBundleDisplayName=port["title"], CFBundleShortVersionString=spec["version"], CFBundleVersion="1",
                TransplantABI=build_library.abi() + "-mac1", TransplantSDK=sdk, DaisyProgram=binary.name,
                DAISYArguments=spec.get("arguments", []))
    with tempfile.TemporaryDirectory(dir=package.parent) as tmp, (dest / "library.log").open("w") as log:
        out = Path(tmp)
        guest = out / "MacGame.dylib"
        say("link", 0.12, "Relinking the Mac executable for iOS")
        hosts = mac_game.providers(directory / "host.names")
        redirects = directory / "redirect.names"
        imports = mac_game.redirects(redirects if redirects.exists() else None)
        with redirect_stdout(log):
            image = mac_game.Image(binary)
            if hashlib.sha256(image.data).hexdigest() != spec["sha256"]:
                raise Problem("The Mac game changed during the build.")
            body = mac_game.link(image, hosts, sdk == "iphonesimulator", mac_game.unbound(directory / "unbound.names"),
                                 imports, package=True)
            adapt(body, spec.get("edits", []))
            guest.write_bytes(body)
        say("host", 0.42, "Building the iOS window and checking imports")
        adapter = make_adapter(directory, spec, sdk, out, log)
        exports = {line.split()[-1] for line in mac_game.lines("dyld_info", "-exports", adapter) if line.split()}
        missing = (set(hosts.values()) | set(imports.values()) | {"_transplant_mac_start"}) - exports
        if missing:
            raise Problem("Missing iOS adapter exports: " + ", ".join(sorted(missing)))
        for lib in (adapter, guest):
            subprocess.run(["xcrun", "dyld_info", "-validate_only", lib], check=True, stdout=log, stderr=log)
            build_library.unsigned(lib)
        # A subsequent build replaces the package. Retain symbols under its unique
        # guest UUID so a report from a previous install can still be read.
        uuid = mac_game.lines("dwarfdump", "--uuid", guest)[0].split()[1]
        symbols = dest / "symbols" / uuid
        symbols.mkdir(parents=True)
        for lib in (adapter, guest):
            debug = out / (lib.name + ".dSYM")
            if not debug.is_dir():
                subprocess.run(["xcrun", "dsymutil", lib, "-o", debug], check=True, stdout=log, stderr=log)
            shutil.move(debug, symbols / debug.name)
        with (symbols / "game.nm").open("wb") as names:
            subprocess.run(["xcrun", "nm", "-n", image.path], check=True, stdout=names, stderr=log)
        print(f"Mac guest UUID {uuid}", file=log)
        say("package", 0.58, "Packing the game and its files for Transplant")
        part = out / "part.zip"
        with zipfile.ZipFile(part, "w", zipfile.ZIP_DEFLATED, compresslevel=3) as z:
            z.writestr("Info.plist", plistlib.dumps(info))
            z.write(adapter, "game.dylib")
            z.write(guest, "Frameworks/MacGame.dylib")
            for file, name in resources(root, spec):
                z.write(file, name)
            if cover:
                z.write(cover, "LauncherArt.jpg")
        say("check", 0.9, "Checking the unsigned package")
        with zipfile.ZipFile(part) as z:
            if z.testzip() is not None:
                raise Problem("The game package did not pass verification.")
        os.replace(part, package)
        print(f"Built {package.name} for {sdk}", file=log)
