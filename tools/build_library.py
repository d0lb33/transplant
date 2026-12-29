#!/usr/bin/env python3
"""One Transplant app that holds many games, and the packages it takes.

  build_library.py app <outdir> [--sdk iphonesimulator] [--ipa <new.ipa>]
        The app without any game. Install it as any other unsigned IPA. Its program is only a starter (ios/Starter.m), and the
        rest is an engine beside it that an update can take the place of (ios/Engine.h).
        --engine <new.transplantengine>   that update, for a device that has the app: the same engine, without the IPA
  build_library.py names <folder made by build_ios.py> <new.dylib>
        The code of that package with the names of its functions, for atos and a crash report: a package leaves them out.
        Its functions are at the same addresses as long as the folder is not built again.
  build_library.py game <folder made by build_ios.py> <new.transplant>
        A package of a game that is already translated for that SDK, with its launcher if it has one. Nothing in it is
        signed: the app does that on the device with the player's certificate (ios/GameSign.m).

A package fits the version of Transplant that it was made with (DAISY_ABI). ios/Library.h describes both sides."""
import argparse
import json
from concurrent.futures import ProcessPoolExecutor
import hashlib
import os
from pathlib import Path
import plistlib
import re
import shutil
import ssl
import subprocess
import sys
import tempfile
import time
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import build_ios  # noqa: E402
import places  # noqa: E402
import rebuild_ios  # noqa: E402

HERE = Path(build_ios.HERE)
ICON = HERE / "app/transplant/Transplant.icon"      # layers that the system makes every look from (icon.py beside it)
# what the app and a game's libraries have to agree on
SHARED = [*rebuild_ios.ABI32, *(HERE / f for f in ("runtime/game_library.h", "w64/w64.h", "ios/GuestHost.h", "runtime/guest_launch.h"))]
KEYS = ("CFBundleIdentifier", "CFBundleDisplayName", "CFBundleShortVersionString", "CFBundleVersion", "CFBundleName",
        "DaisyTouchInput", "DaisyMenuEscape", "DaisyTapPointer", "DaisyControlsStart", "DaisyStarterOptions")
ENDING = ".transplant"
ENGINE = ".transplantengine"
STARTER = 1       # what ios/Starter.m can do. An engine that needs a newer one says so, and then only a new IPA helps
IMAGES = "-img1"        # behind the version of a package with a modules.img. ios/Library.m has it too


VERSION = HERE / "runtime/library_version.json"


def abi_record():
    """What a person wrote down about the headers as they are now: the version of the packages that fit them, and the older
    versions that still do. None: the headers changed since, so nobody knows whether older packages fit."""
    record = json.loads(VERSION.read_text())
    return record if record["headers"] == rebuild_ios.digest(*SHARED)[:16] else None


def abi():
    """The version of a package. An edit of the headers that games do not notice, such as a new function of the app, keeps it
    when runtime/library_version.json says so. Without that the headers' own sum is the version: a new one for every edit."""
    record = abi_record()
    return record["version"] if record else rebuild_ios.digest(*SHARED)[:16]


def abi_defines():
    record = abi_record()
    fits = [abi(), *(record["fits"] if record else [])]
    return [f"DAISY_ABI=0x{fits[0]}ull", "DAISY_ABI_FITS=" + ",".join(f"0x{v}ull" for v in fits)]


def apple_issuers(dest):
    """Apple's public certificates that developers' ones are issued with, from this Mac's keychains."""
    found = set()
    for name in ("Apple Worldwide Developer Relations Certification Authority", "Apple Root CA"):
        for chain in ([], ["/System/Library/Keychains/SystemRootCertificates.keychain"]):
            r = subprocess.run(["security", "find-certificate", "-a", "-p", "-c", name, *chain], capture_output=True, text=True)
            found |= {ssl.PEM_cert_to_DER_cert(pem) for pem in re.findall(r"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----\n?", r.stdout, re.S)}
    dest.write_bytes(b"".join(sorted(found)))
    print(f"Apple's certificates in the app: {len(found)}", flush=True)
    return [(str(dest), False)] if found else []


def compile_one(job):
    cmd, env = job
    r = subprocess.run(cmd, capture_output=True, text=True, env=env)
    return r.returncode, f"{cmd[-3]}\n{r.stderr[:3000]}"


def engine64(out, sdk, min_ios, defines):
    """The runtime of 64-bit games as one object with a single name in it, daisy_engine64 (ios/Engine64.h)."""
    w64, thk, objs = HERE / "w64", out / "w64_thk", out / f"w64_{sdk}"
    env, path = build_ios.xcode_env(sdk)
    tables = build_ios.steam_tables()
    for d in (thk, objs):
        shutil.rmtree(d, ignore_errors=True)
        d.mkdir()
    _, phone = build_ios.xcode_env("iphoneos")
    names = [f for f in sorted(os.listdir(w64)) if f.endswith((".c", ".m")) and f not in build_ios.W64_SKIP and f != "a64glue.c"]
    jobs = [(str(w64 / f), str(thk / f"{Path(f).stem}.a64{Path(f).suffix}"), phone, min_ios, env.get("DEVELOPER_DIR", "")) for f in names]
    with ProcessPoolExecutor(max_workers=min(len(jobs), os.cpu_count() or 4)) as ex:
        for src, _, rc, so, se in ex.map(build_ios._gen_thunk64, jobs):
            if rc:
                raise SystemExit(f"a64thunks failed on {src}:\n{so}\n{se}")
        cc = build_ios._ios_cc((sdk, path), min_ios) + [
            "-Os", "-g", "-w", "-fmodules", "-fvisibility=hidden", "-fno-common", "-include", str(HERE / "runtime/game_library.h"),
            *(f"-D{d}" for d in build_ios.HOST_DEFINES + ["DAISY_EXTERNAL_W64_IMAGES=1"] + defines),
            *(f"-I{HERE / d}" for d in (".", "w64", "runtime/arm64", "runtime", "ios")), f"-I{tables}"]
        sources = [(w64 / "a64glue.c", ["-O2"]), (HERE / "ios/AppHost64.m", ["-fobjc-arc"])] + [(Path(j[1]), []) for j in jobs]
        made = [objs / (p.name + ".o") for p, _ in sources]
        bad = [text for rc, text in ex.map(compile_one, [(cc + flags + ["-c", str(p), "-o", str(o)], env) for (p, flags), o in zip(sources, made)]) if rc]
    if bad:
        raise SystemExit("The 64-bit runtime did not compile:\n" + "\n".join(bad[:3]))
    whole = out / f"engine64-{sdk}.o"
    subprocess.run(build_ios._ios_cc((sdk, path), min_ios) + ["-r", "-nostdlib", "-Wl,-exported_symbol,_daisy_engine64", "-o", str(whole), *map(str, made)], check=True, env=env)
    names = subprocess.run(["xcrun", "nm", "-gU", str(whole)], capture_output=True, text=True, check=True).stdout.split()[2::3]
    if names != ["_daisy_engine64"]:
        raise SystemExit(f"The 64-bit runtime is not closed: {names[:10]}")
    print(f"64-bit runtime: {len(made)} files, {whole}", flush=True)
    return whole


def shell(plist, args):
    """One name for what only a new IPA can change: the starter, the icon and what iOS reads of the app. Not its version."""
    mark = hashlib.sha256(json.dumps({k: v for k, v in plist.items() if k not in ("CFBundleVersion", "CFBundleShortVersionString")}, sort_keys=True).encode())
    art = Path(args.asset_catalog) if args.asset_catalog else ICON
    for p in [HERE / "ios/Starter.m", *sorted(p for p in art.rglob("*") if p.is_file() and not p.name.startswith("."))]:
        mark.update(p.name.encode() + b"\0" + p.read_bytes())
    mark.update(f"{args.min_ios} {bool(args.device_shaders)}".encode())
    return mark.hexdigest()[:12]


def split(app, sdk, min_ios, env):
    """Xcode made the app's program as a library. That is the engine. ios/Starter.m takes its place in front of it."""
    program, engine = app / app.stem, app / "Frameworks/engine.dylib"
    engine.parent.mkdir(exist_ok=True)
    program.rename(engine)
    run = lambda *cmd: subprocess.run([str(c) for c in cmd], check=True, env=env, capture_output=True, text=True).stdout     # noqa: E731
    run("xcrun", "install_name_tool", "-id", "@rpath/engine.dylib", engine)
    # iOS loads the engine's own system libraries with the app, from its cache. Loaded later they take so long that iOS gives up on the app
    system = sorted(set(re.findall(r"/System/Library/Frameworks/(\w+)\.framework/", run("xcrun", "otool", "-L", engine))))
    target = f"arm64-apple-ios{min_ios}" + ("-simulator" if sdk == "iphonesimulator" else "")
    # A Mac game runs on the main thread, which has 8 MB there and 1 MB here
    part = app.parent / "Starter.o"         # on its own, or clang puts a dSYM into the app
    run("xcrun", "-sdk", sdk, "clang", "-target", target, "-Os", "-g", "-fobjc-arc", "-fmodules", "-Wall", "-Wextra", "-Werror", "-c", HERE / "ios/Starter.m", "-o", part)
    run("xcrun", "-sdk", sdk, "clang", "-target", target, "-fobjc-arc", "-Wl,-stack_size,0x800000", part, "-framework", "Foundation", *(f"-Wl,-needed_framework,{f}" for f in system), "-o", program)
    symbols = Path(f"{app}.dSYM")
    if symbols.is_dir():
        shutil.rmtree(app.parent / "engine.dylib.dSYM", ignore_errors=True)
        symbols.rename(app.parent / "engine.dylib.dSYM")
        run("xcrun", "dsymutil", program, "-o", symbols)
    if sdk == "iphonesimulator":
        for f in (engine, program):
            run("codesign", "-f", "-s", "-", f)


def engine_package(app, to):
    """The engine alone, for a device that has the app: ios/Engine.m takes it. Unsigned, like a game."""
    info = plistlib.loads((app / "Info.plist").read_bytes())
    record = abi_record()
    keep = ("CFBundleShortVersionString", "CFBundleVersion", "CFBundleSupportedPlatforms", "MinimumOSVersion", "TransplantStarter", "TransplantShell", "TransplantMade")
    its = {k: info[k] for k in keep} | {"TransplantEngine": 1, "TransplantABI": abi(), "TransplantFits": [abi(), *(record["fits"] if record else [])]}
    part = to.with_name(to.name + ".part")
    with zipfile.ZipFile(part, "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr("Info.plist", plistlib.dumps(its))
        z.write(app / "Frameworks/engine.dylib", "engine.dylib")
    os.replace(part, to)
    print(f"Engine {its['CFBundleVersion']}: {to}", flush=True)


def build_app(args):
    out = args.out.absolute()
    out.mkdir(parents=True, exist_ok=True)
    env, _ = build_ios.xcode_env(args.sdk)
    name = "Transplant"
    info = Path(build_ios.write_info_plist(str(out), name, args.bundle_id, 0, build_number=args.build_number, app_version=args.app_version,
                                           catalyst=args.sdk == "maccatalyst"))
    plist = plistlib.loads(info.read_bytes())
    plist["UTExportedTypeDeclarations"] = [{
        "UTTypeIdentifier": places.ID + ".package", "UTTypeDescription": "Transplant game", "UTTypeConformsTo": ["public.data"],
        "UTTypeTagSpecification": {"public.filename-extension": [ENDING[1:]]}}, {
        "UTTypeIdentifier": places.ID + ".engine", "UTTypeDescription": "Transplant update", "UTTypeConformsTo": ["public.data"],
        "UTTypeTagSpecification": {"public.filename-extension": [ENGINE[1:]]}}]
    plist["NSLocalNetworkUsageDescription"] = "Transplant gets games from your Mac, and keeps saves the same on your devices."
    plist["NSBonjourServices"] = ["_transplant._tcp", "_transplant-pair._tcp"]       # ios/Nearby.h
    plist["CFBundleURLTypes"] = [{"CFBundleURLName": places.ID + ".reopen", "CFBundleURLSchemes": [
        "transplant-library" if args.bundle_id == places.ID else args.bundle_id.lower()]}]     # reopen in ios/LibraryUI.m. A second app has its own
    if args.name:
        plist["CFBundleDisplayName"] = args.name
    plist["CFBundleDocumentTypes"] = [{"CFBundleTypeName": "Saves of a game", "CFBundleTypeRole": "Editor", "LSHandlerRank": "Alternate",
                                       "LSItemContentTypes": ["public.zip-archive"]}]       # a backup of ios/Saves.m, from AirDrop or Files
    plist["UILaunchScreen"] = {"UIColorName": "Launch"}      # dark, like the library and the games: the app restarts to change games
    phone = args.sdk != "maccatalyst"
    if phone:
        plist["TransplantStarter"], plist["TransplantShell"] = STARTER, shell(plist, args)
        plist["TransplantMade"] = args.made or int(time.time())
    info.write_bytes(plistlib.dumps(plist))
    catalog, icon = out / "Assets.xcassets", out / "AppIcon.icon"       # the build setting for the icon has this name
    layered = not args.asset_catalog and ICON.is_dir()
    shutil.rmtree(icon, ignore_errors=True)
    if layered:
        shutil.copytree(ICON, icon)
    shutil.rmtree(catalog, ignore_errors=True)
    if args.asset_catalog:
        build_ios.extra_resources(None, args.asset_catalog)     # says what is wrong with it
        shutil.copytree(args.asset_catalog, catalog)
    elif not layered:
        (catalog / "AppIcon.appiconset").mkdir(parents=True)        # Xcode asks for one
    (catalog / "Launch.colorset").mkdir(parents=True)
    mark = {"info": {"author": "xcode", "version": 1}}
    (catalog / "Contents.json").write_text(json.dumps(mark))
    if not args.asset_catalog and not layered:
        (catalog / "AppIcon.appiconset/Contents.json").write_text(json.dumps(mark | {"images": []}))
    (catalog / "Launch.colorset/Contents.json").write_text(json.dumps(mark | {"colors": [{"idiom": "universal", "color": {
        "color-space": "srgb", "components": {"red": "0.035", "green": "0.035", "blue": "0.047", "alpha": "1.000"}}}]}))
    ios = HERE / "ios"
    sources = build_ios.host32(False) + [(str(ios / f), "-O2") for f in ("Library.m", "LibraryUI.m", "GameMove.m", "Saves.m", "MacFiles.m", "GameSign.m", "Nearby.m", "NearbyOut.m", "SaveSync.m", "SyncLink.m", "Engine.m")]
    defines = ["DAISY_LIBRARY_HOST=1", *(["_mh_execute_header=_mh_dylib_header"] if phone else []), *abi_defines()]
    resources = apple_issuers(out / "AppleIssuers.der") + build_ios.extra_resources(None, catalog) + ([(str(icon), False)] if layered else [])
    maker = []
    if args.device_shaders and args.sdk != "maccatalyst":
        more, flags, words = build_ios.shader_maker(str(out), [args.sdk])
        defines, maker, resources = defines + more, flags[args.sdk], resources + words
    wide = [] if args.sdk == "maccatalyst" else [f"$(SRCROOT)/{engine64(out, args.sdk, args.min_ios, defines).name}"]    # a Mac has tools/daisy64.py
    build_ios.write_xcodeproj(
        str(out), name, args.bundle_id, args.min_ios, "universal", "", sources, resources, None,
        str(HERE / "runtime"), str(ios), supported_platforms=args.sdk, sdkroot=args.sdk, build_number=args.build_number, app_version=args.app_version,
        preproc_defs=["PE2_IOS_GDI=1", "DAISY_EXTERNAL_GUEST_WINDOW=1"] + defines,
        other_ldflags=["-Wl,-U,_pe2_layer_trace", "-Wl,-U,_pe2_present_surface"] + wide + maker,
        extra_frameworks=["PhotosUI", "Network"],
        build_settings={"GCC_PREFIX_HEADER": "$(SRCROOT)/" + os.path.relpath(HERE / "runtime/game_library.h", out), "GCC_PRECOMPILE_PREFIX_HEADER": "NO",
                        **({"MACH_O_TYPE": "mh_dylib"} if phone else {})})
    if args.sdk == "maccatalyst":       # for tests: signed for this Mac only, so without a team, and so are its games
        (out / "Mac.entitlements").write_bytes(plistlib.dumps(
            build_ios.CATALYST_ENTITLEMENTS | {"com.apple.security.cs.disable-library-validation": True}))
    app = out / "Derived/Build/Products" / f"Release-{args.sdk}" / f"{name}.app"
    if phone:           # Xcode does not make again what split moved
        for old in (app, Path(f"{app}.dSYM"), app.parent / "engine.dylib.dSYM"):
            shutil.rmtree(old, ignore_errors=True)
    build_ios.run_xcode(str(out), name, None, args.sdk, env, True, quiet=True)
    if phone:
        split(app, args.sdk, args.min_ios, env)
    if args.engine:
        engine_package(app, args.engine)
    if args.ipa:
        subprocess.run([sys.executable, "-I", "-B", str(HERE / "tools/package_ios.py"), app, args.ipa, "--no-game", "--symbols"], check=True, env=env)


class Guest64:
    """A 64-bit build, with the names of rebuild_ios.Guest32 that are read here."""
    movies, wide = "", True

    def __init__(self, out):
        state = rebuild_ios.load(out, True)
        self.sdk, self.min_ios = state["sdk"], state["min_ios"]
        text = (out / "src64/ios_app64_config.c").read_text()
        self.app = rebuild_ios.Guest32.text(re.search(r"daisy64_ios_app_name = (.*);$", text, re.M)[1])
        self.steam = int(re.search(r"pe2_ios_steam_appid = (\d+)", text)[1])
        self.bundle_id = re.search(r'PRODUCT_BUNDLE_IDENTIFIER = "?([^";]+)', (rebuild_ios.project(out) / "project.pbxproj").read_text())[1]


def images_apart(build, images, source):
    """Writes the images of a 64-bit game's modules to one file, and the assembler source that takes the place of what
    tools/lift_cache.py made for each: `img` is where the image is in that file. In the library they took addresses twice,
    there and where the program has them. The app maps them from the file (w64/a64glue.c). False: there are none."""
    page, text = 0x4000, []
    with open(images, "wb") as out:
        for s in sorted((build / "src64").glob("m*.s")):
            old = s.read_text()
            new, n = re.subn(r'\.section __DATA,__a64img\n\.p2align 14\n(.*\n_\w+_img:\n)\.incbin "([\w.]+)"\n',
                             lambda m: f".section __DATA,__const\n.p2align 3\n{m[1]}.quad {out.tell()}\n", old)
            name = re.search(r'\.incbin "([\w.]+)"', old)
            if n != 1 or ".incbin" in new:
                raise SystemExit(f"{s} is not as tools/lift_cache.py writes it")
            with open(s.parent / name[1], "rb") as f:
                shutil.copyfileobj(f, out, 1 << 20)
            out.write(bytes(-out.tell() % page))
            text.append(new)
    source.write_text("".join(text))
    return bool(text)


def link(build, game, to, images=None, names=False):
    """The game's translated code and manifest as a library that needs nothing of the app. images: a new file for the
    images of a 64-bit game's modules, which then are not in the library. names: keep those of its functions."""
    wide = isinstance(game, Guest64)
    if not wide:
        rebuild_ios.load(build, False)      # refuses objects made with other headers
    env, sdk = build_ios.xcode_env(game.sdk)
    archives = list(build.glob("lib*Guest64.a" if wide else "lib*Guest.a"))
    own = [HERE / "runtime/arm64/game_library64.c", build / "src64/ios_app64_config.c"] if wide else [HERE / "runtime/arm64/game_library.c", build / "ios_manifest.c"]
    if len(archives) != 1:
        raise SystemExit(f"Expected one archive of translated code in {build}")
    cc = build_ios._ios_cc((game.sdk, sdk), game.min_ios)
    if wide and (build / build_ios.variants64.MANIFEST).is_file():
        cc += ["-DDAISY_PROVIDERS64=1"]
    # Every byte of it takes one of the few addresses of an iPhone, twice while it loads. Nothing unwinds through translated code
    take, small = ["-force_load", archives[0]], [*build_ios.buildcache.LINK_GUEST, "-Wl,-no_compact_unwind", *([] if names else ["-Wl,-x"])]
    if images:
        own.append(to.with_suffix(".images.s"))
        if images_apart(build, images, own[-1]):
            take = [archives[0]]        # not all of it: the images' own members are not asked for any more
    r = subprocess.run(cc + [
        "-O2", "-w", "-fvisibility=hidden", f"-DDAISY_ABI=0x{abi()}ull", f"-I{HERE / 'runtime/arm64'}", f"-I{HERE / 'runtime'}", f"-I{HERE}", f"-I{HERE / 'w64'}",
        "-dynamiclib", "-o", str(to), "-install_name", "@rpath/game.dylib", *map(str, own),
        *map(str, take), *small, "-Wl,-exported_symbol,_daisy_game64_entry" if wide else "-Wl,-exported_symbol,_daisy_game_entry", "-Wl,-headerpad,0x1000", "-Wl,-no_adhoc_codesign"],
        capture_output=True, text=True, env=env)
    if r.returncode:
        raise SystemExit("The game's library did not link:\n" + r.stderr[-6000:])
    unsigned(to)


def unsigned(lib):
    if "not signed at all" not in subprocess.run(["codesign", "-d", lib], capture_output=True, text=True).stderr:
        raise SystemExit(f"{lib.name} has a signature already")


def launcher(build, sdk, to):
    """The game's own launcher with its runtime, made again if the sources have changed since the build."""
    folder = build / "launcher"
    game = rebuild_ios.Guest32(folder)
    env, path = build_ios.xcode_env(sdk)
    lib = Path(build_ios.launcher_library(str(folder), str(folder / f"lib{build_ios.file_stem(game.app)}Guest.a"), (sdk, path), game.min_ios,
                                          env.get("DEVELOPER_DIR", ""), again=False))
    shutil.copyfile(lib, to)
    subprocess.run(["codesign", "--remove-signature", to], capture_output=True)     # the linker's own, for a simulator
    unsigned(to)


def resources(build, game):
    """(name in the package, file or folder) of what the game's own app would have, found where build_ios.py puts it."""
    found = [(n, build / n) for n in ("GameFiles.plist", build_ios.RUNTIME, build_ios.VIDEOS, game.movies) if n and (build / n).exists()]
    if not (build / "GameFiles.plist").exists():
        found.append(("data", (build / "data").resolve()))
    found += [(p.name, p) for p in sorted(build.glob("LauncherArt.*"))]
    if isinstance(game, Guest64) and (build / build_ios.variants64.MANIFEST).is_file():
        found.append((build_ios.variants64.MANIFEST, build / build_ios.variants64.MANIFEST))
    if game.steam:      # --steam account: what Steam on this Mac confirmed. The game's own app has it too
        profile = build / "helper" / "SteamProfile.plist"
        if not profile.is_file():
            raise SystemExit("The build has no SteamProfile.plist, so the game could not tell that you own it. Build it again with --steam account")
        found.append((profile.name, profile))
    project = next(build.glob("*.xcodeproj")) / "project.pbxproj"
    shaders = re.search(r'path = "?([^";]*shaders\.metallib)"?;', project.read_text())
    if shaders:
        library = (build / shaders[1]).resolve()
        found.append(("shaders.metallib", library))
        found += [(n, library.parent / n) for n in ("shaders.json",) if isinstance(game, Guest64)]
    stages = re.search(r'path = "?([^";]*/sc)"?;', project.read_text()) if isinstance(game, Guest64) else None
    if stages:
        found.append(("sc", (build / stages[1]).resolve()))
    return found


def built(build):
    wide = (build / "src64").is_dir()
    if not wide and not (build / "ios_manifest.c").exists():
        raise SystemExit(f"{build} is not a build of tools/build_ios.py")
    return Guest64(build) if wide else rebuild_ios.Guest32(build)


def build_names(args):
    if os.path.lexists(args.library):
        raise SystemExit("Choose a new file")
    build, game = args.build.absolute(), built(args.build.absolute())
    with tempfile.TemporaryDirectory(dir=args.library.absolute().parent) as tmp:
        lib = Path(tmp) / "game.dylib"
        link(build, game, lib, Path(tmp) / "modules.img" if isinstance(game, Guest64) else None, names=True)
        os.replace(lib, args.library)


def build_game(args):
    build = args.build.absolute()
    if args.package.suffix != ENDING or os.path.lexists(args.package):
        raise SystemExit(f"Choose a new file that ends in {ENDING}")
    game = built(build)
    wide = isinstance(game, Guest64)
    first = (build / "launcher/ios_manifest.c").exists()
    app = plistlib.loads((build / "Info.plist").read_bytes())
    info = {k: app[k] for k in KEYS if k in app and "$(" not in str(app[k])}
    # No CFBundleExecutable: codesign would take the folder for a signed bundle and ask for a seal of its resources
    info |= {"CFBundleIdentifier": game.bundle_id, "CFBundlePackageType": "BNDL",
             "CFBundleName": game.app, "TransplantABI": abi() + (IMAGES if wide else ""), "TransplantSDK": game.sdk, "DaisyProgram": rebuild_ios.program(build)}
    args.package.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=args.package.parent) as tmp:
        lib, part = Path(tmp) / "game.dylib", Path(tmp) / "part.zip"
        images = Path(tmp) / "modules.img" if wide else None
        link(build, game, lib, images)
        if first:
            launcher(build, game.sdk, Path(tmp) / build_ios.LAUNCHER_LIB)
        with zipfile.ZipFile(part, "w", zipfile.ZIP_DEFLATED, compresslevel=6) as z:
            z.writestr("Info.plist", plistlib.dumps(info))
            z.write(lib, "game.dylib")
            if images:
                z.write(images, images.name)
            if first:
                z.write(Path(tmp) / build_ios.LAUNCHER_LIB, f"Frameworks/{build_ios.LAUNCHER_LIB}")
            for name, path in resources(build, game):
                for f in [path] if path.is_file() else sorted(path.rglob("*")):
                    if f.is_file() and f.name != ".DS_Store" and not f.name.startswith("._"):
                        z.write(f, name if f == path else f"{name}/{f.relative_to(path).as_posix()}")
        os.replace(part, args.package)
    with open(args.package, "rb") as f:      # it can hold all of a game
        digest = hashlib.file_digest(f, "sha256").hexdigest()
    print(f"{digest}  {args.package}\n{game.bundle_id} for {game.sdk}, unsigned, made for version {abi()}", flush=True)


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="what", required=True)
    a = sub.add_parser("app")
    a.add_argument("out", type=Path)
    a.add_argument("--sdk", choices=["iphoneos", "iphonesimulator", "maccatalyst"], default="iphoneos")
    a.add_argument("--ipa", type=Path)
    a.add_argument("--engine", type=Path, help=f"Also write the engine alone, a file that ends in {ENGINE}: an update for a device that has the app")
    a.add_argument("--made", type=int, help="When it was made, in seconds since 1970, in place of now. The later engine wins")
    a.add_argument("--bundle-id", default=places.app_id(), type=build_ios.check_bundle_id)
    a.add_argument("--name", help="The name on the Home Screen, for a second app beside the first")
    a.add_argument("--min-ios", default="18.0")
    a.add_argument("--app-version", default="1.0")
    a.add_argument("--build-number", type=int, default=1)
    a.add_argument("--asset-catalog", help="An .xcassets folder containing AppIcon, in place of Transplant's own icon")
    a.add_argument("--device-shaders", action="store_true", help="The app makes Direct3D 12 shaders that a game's package lacks (docs/IOS.md). Experimental")
    g = sub.add_parser("game")
    g.add_argument("build", type=Path)
    g.add_argument("package", type=Path)
    n = sub.add_parser("names")
    n.add_argument("build", type=Path)
    n.add_argument("library", type=Path)
    args = p.parse_args()
    if args.what == "app" and args.ipa and args.sdk != "iphoneos":
        p.error("--ipa needs --sdk iphoneos")
    if args.what == "app" and args.engine and (args.sdk == "maccatalyst" or args.engine.suffix != ENGINE):
        p.error(f"--engine needs an iPhone or simulator SDK and a file that ends in {ENGINE}")
    {"app": build_app, "game": build_game, "names": build_names}[args.what](args)


if __name__ == "__main__":
    main()
