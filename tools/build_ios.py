#!/usr/bin/env python3
"""Build a 32-bit or 64-bit Windows program into a native arm64 iOS / iPadOS Xcode project using DAISY.

Example (32-bit or 64-bit auto-detected from the PE header):
  python3 tools/build_ios.py /path/to/game build/MyGame MyGame.exe --auto \\
      --name MyGame --bundle-id local.daisy.MyGame
"""
import argparse
from concurrent.futures import ProcessPoolExecutor
import glob
import gzip
import hashlib
import json
import mmap
import os
from pathlib import Path
import plistlib
import shutil
import re
import struct
import subprocess
import sys
import time


def ensure_capstone():
    """The lifter needs capstone: without it, rerun this script with DAISY.app's Python, which has it."""
    try:
        import capstone  # noqa: F401
    except ImportError:
        for cand in (
            "/Applications/DAISY.app/Contents/Resources/py/arm64/bin/python3",
            os.path.expanduser("~/Applications/DAISY.app/Contents/Resources/py/arm64/bin/python3"),
        ):
            if os.path.isfile(cand) and os.path.realpath(sys.executable) != os.path.realpath(cand):
                os.execv(cand, [cand, "-I", "-B", *sys.argv])
        raise SystemExit("Python package 'capstone' is required (or install DAISY.app in /Applications).")

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(HERE, "tools"))

import build as daisy_build  # noqa: E402
import fault_rows  # noqa: E402
import guest_archive  # noqa: E402
import game_data  # noqa: E402
import lift_cache  # noqa: E402
import module_places  # noqa: E402
import places  # noqa: E402
import buildcache  # noqa: E402
import build_jobs  # noqa: E402
import dxil_kit  # noqa: E402
import steam_sdk  # noqa: E402
import steamstub  # noqa: E402
import unreal_starter  # noqa: E402
import variants64  # noqa: E402


def c_str(s):
    """A C string literal for s (UTF-8), safe whatever it holds: quotes, backslashes, newlines, '?' or non-ASCII."""
    out = []
    for b in str(s).encode("utf-8", "surrogateescape"):
        ch = chr(b)
        if 0x20 <= b < 0x7f and ch not in '"\\?':
            out.append(ch)
        else:
            out.append(f"\\{b:03o}")
    return '"' + "".join(out) + '"'


def check_name(name):
    """An app name becomes a folder, file and Xcode target name: no path separators or control characters."""
    if not name or name in (".", "..") or "/" in name or ":" in name or any(ord(c) < 0x20 or ord(c) == 0x7f for c in name):
        raise SystemExit(f"--name {name!r} cannot be used as an app name (no '/', ':' or control characters).")
    return name


def check_bundle_id(bundle_id):
    if not re.fullmatch(r"[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+", bundle_id):
        raise SystemExit(f"--bundle-id {bundle_id!r} is not a valid bundle identifier "
                         "(letters, digits and '-', in dot-separated parts, e.g. local.daisy.MyGame).")
    return bundle_id


def file_stem(name):
    """name reduced to letters, digits, '-' and '_', for generated file names used unquoted in build settings."""
    return re.sub(r"[^A-Za-z0-9_-]", "", name) or "App"


def warn(msg):
    print(f"warning: {msg}", file=sys.stderr, flush=True)

RUNTIME_SKIP = {
    "main.c", "plughost.c", "steam32.c", "user32.m", "gl32.m",
    "gui32.m", "gui32_font.m", "gui32_more.m", "gui32_wapi.m", "w32glue.m",
}
IOS32_SKIP = {"AppHost64.m", "GuestLauncher.m", "Library.m", "LibraryUI.m", "GameMove.m", "GameSign.m", "Nearby.m", "NearbyOut.m", "SaveSync.m", "Saves.m", "MacFiles.m", "SyncLink.m", "Engine.m", "Starter.m"}     # from Library.m on: tools/build_library.py
# ios/ files that a launcher has a copy of its own of (ios/GuestHost.h), and names for their classes that differ from the app's
LAUNCHER_IOS = ("GuestLauncher.m", "GuestRun.m", "gdi_uikit.m", "movies_uikit.m", "user32_uikit.m")
LAUNCHER_CLASSES = ("DaisyFilePanel", "DaisyGuestCanvas", "DaisyGuestPanel", "DaisyGdiPresenter")
LAUNCHER_LIB = "GuestLauncher.dylib"
RUNTIME = "Runtime"     # the folder of the app with DLLs that are not the game's
VIDEOS = "Videos"       # and the one with copies of its videos
W64_SKIP = {"seh.s", "steam64.m"}
# DLLs of a game folder that are not translated: the runtime has its own. Steam has no client on iOS, and
# w64/steam_none.c answers for it.
NATIVE64 = ("api-ms-", "ext-ms-", "ucrtbase", "msvcrt.", "dbghelp", "xinput", "steamclient64.dll")
STEAM64 = {"steam_api64.dll", "steamclient64.dll", "steamclient.dll"}
MRC_FILES = {"d3d9_api.m", "d3d9_device.m", "d3d9_draw.m", "d3dx9.m", "ddraw.m", "wic.m", "wininet32.m"}
IOS_FRAMEWORKS = [
    "UIKit", "Foundation", "Metal", "QuartzCore", "CoreGraphics",
    "CoreText", "ImageIO", "AVFoundation", "AudioToolbox", "Security", "GameController", "UniformTypeIdentifiers",
]
# Where 64-bit modules go. Measured on an iPhone with iOS 27.3 (w64/vm_free.h reports it when a module has no room):
# addresses end at 0x7180000000, and from 0x7030f80000 up nothing is there. Lower down almost everything is taken, some of
# it by reservations. The simulator is a Mac process, in which 1 TB is free. So is a Mac Catalyst app, but the addresses of
# an iPhone are free there too: macOS 27 puts its own memory at 0x7180000000 and up (none lower in 1,560 launches). A
# module's address is in its translated code, so with an iPhone's addresses both use the same code (layout64). They are near
# the top because the app that holds many games keeps the rest for itself (w64/a64glue.c, LIBRARY_AT).
DEVICE_TOP64 = 0x717f000000
DEVICE_FLOOR64 = 0x7040000000
MAC_BASE64 = 0x10000000000         # the simulator, and Mac Catalyst where layout64 says so
# What a Mac Catalyst app may do: the Mac's sandbox, the files the player picks, and a network connection a game opens.
CATALYST_ENTITLEMENTS = {
    "com.apple.security.app-sandbox": True,
    "com.apple.security.files.user-selected.read-write": True,   # the picker asks for both, and with read-only the choice is dropped without a word
    "com.apple.security.files.bookmarks.app-scope": True,      # the game zip the player chose, at the next launch
    "com.apple.security.network.client": True,
}


def xcrun_sdk(target):
    """Mac Catalyst is the iOS side of the Mac's SDK."""
    return "macosx" if target == "maccatalyst" else target


def triple(target, min_ios):
    return f"arm64-apple-ios{min_ios}" + {"iphonesimulator": "-simulator", "maccatalyst": "-macabi"}.get(target, "")


def xcode_env(sdk_name="iphoneos"):
    sdk_name = xcrun_sdk(sdk_name)
    env = dict(os.environ)
    r = subprocess.run(["xcrun", "--sdk", sdk_name, "--show-sdk-path"], capture_output=True, text=True, env=env)
    if r.returncode != 0 and os.path.isdir("/Applications/Xcode.app/Contents/Developer"):
        env["DEVELOPER_DIR"] = "/Applications/Xcode.app/Contents/Developer"
        r = subprocess.run(["xcrun", "--sdk", sdk_name, "--show-sdk-path"], capture_output=True, text=True, env=env)
    if r.returncode != 0:
        raise SystemExit(f"Could not locate {sdk_name} SDK via xcrun. Install Xcode and set DEVELOPER_DIR.")
    return env, r.stdout.strip()


def is_pe64(path):
    with open(path, "rb") as f:
        b = f.read(4096)
    if len(b) < 0x40 or b[:2] != b"MZ":
        return False
    pe = struct.unpack_from("<I", b, 0x3c)[0]
    if pe + 26 > len(b) or b[pe:pe + 4] != b"PE\0\0":
        return False
    return struct.unpack_from("<H", b, pe + 24)[0] == 0x20b


def find_exe(gamedir, name):
    """Locate a Windows binary inside gamedir.

    - If `name` includes a directory component (e.g. `x64/App.exe`), resolve that exact relative path
      (case-insensitively) and fail if it does not exist rather than silently picking another copy.
    - If `name` is a bare filename, search `gamedir` (including `x64/` and `Win64/`), preferring the
      shallowest match.
    """
    norm = name.replace("\\", "/").lstrip("/")
    # Resolve each component to its spelling on disk (exact first, else case-insensitive): the Mac's disk ignores
    # case but iOS's does not, so the name the app is built with must be the file's real one.
    parts = [p for p in norm.split("/") if p and p != "."]
    cur = gamedir
    for part in parts:
        try:
            entries = os.listdir(cur)
        except OSError:
            cur = None
            break
        match = part if part in entries else next((e for e in entries if e.lower() == part.lower()), None)
        if not match:
            cur = None
            break
        cur = os.path.join(cur, match)
    if cur and os.path.isfile(cur):
        return cur
    if len(parts) > 1:
        raise SystemExit(f"{name} not in {gamedir}")
    target = norm.lower()
    best = None
    for root, dirs, files in os.walk(gamedir):
        depth = 0 if root == gamedir else os.path.relpath(root, gamedir).count(os.sep) + 1
        if depth >= 4:
            dirs[:] = []
            continue
        dirs[:] = sorted(d for d in dirs if d.lower() not in ("_commonredist", "redist", "sdk", "linux64", "osx64"))
        for f in sorted(files):
            if f.lower() == target:
                cand = (depth, os.path.join(root, f))
                if best is None or cand[0] < best[0]:
                    best = cand
    if best:
        return best[1]
    raise SystemExit(f"{name} not in {gamedir}")


def _ios_env(dev_dir):
    env = dict(os.environ)
    if dev_dir:
        env["DEVELOPER_DIR"] = dev_dir
    return env


# Translated code is mostly ordered loads and atomics. The default iOS processor is older than the cheap forms of both
# (ldapr and the one-instruction atomics) and got ldar and retry loops. Older devices than the A14 are not supported.
GUEST_CPU = ["-mcpu=apple-a14"]
# Sound, lighting and vector data without the fences that keep every access in x86's order (docs/ARM64.md, Memory
# order). DAISY_A64_ORDER=tso brings them back, for a game that turns out to need them. Workers inherit it.
os.environ.setdefault("DAISY_A64_ORDER", "light")


def _ios_cc(sdk, min_ios):
    name, path = sdk
    return ["xcrun", "--sdk", xcrun_sdk(name), "clang", "-target", triple(name, min_ios), "-isysroot", path]


def _guest_cc32(folder, sdk, min_ios):
    return _ios_cc(sdk, min_ios) + [
        *GUEST_CPU, "-O2", "-w", "-fno-strict-aliasing",
        "-I", os.path.join(HERE, "runtime", "arm64"),
        "-I", os.path.join(HERE, "runtime"), "-I", folder,
    ]


def _guest_cc64(sdk, min_ios):
    return ["xcrun", "--sdk", xcrun_sdk(sdk[0]), "clang", "-target", triple(sdk[0], min_ios), "-isysroot", sdk[1], "-w", *GUEST_CPU,
            "-O2", "-fno-strict-aliasing", "-I", HERE, "-I", os.path.join(HERE, "w64"), "-I", os.path.join(HERE, "runtime", "arm64")]


def _checkers(tasks):
    """How many parts to look up at once. The preprocessor takes little memory, so only cores and a person's setting count."""
    manual = build_jobs.setting("compile")
    return max(1, min(tasks, manual[1] if manual else (os.cpu_count() or 4) - 2))


_told = [0.0, ""]


def tell_step(stage, done, total, *work):
    """For tools/port_setup.py, which keeps these lines out of the log. At most one a second, but for the first and last of a stage."""
    if os.environ.get("DAISY_STEPS") and (stage != _told[1] or done in (0, total) or time.monotonic() - _told[0] >= 1):
        _told[:] = time.monotonic(), stage
        print("@S", stage, done, total, *work, flush=True)


def told_each(stage, results, total):
    """The results of a pool as they come, and how many there are so far."""
    tell_step(stage, 0, total)
    for n, result in enumerate(results, 1):
        yield result
        tell_step(stage, n, total)


def tell_modules(sizes, n, workers):
    """n of the programs, with these sizes, are translated. One is the work of one process, so a large one holds up the end
    however many others there are: what is left is then as much as all of them would do in that time."""
    rest = sizes[n:]
    tell_step("modules", sum(sizes[:n]), sum(sizes), max(sum(rest), max(rest) * min(workers, len(rest))) if rest else 0)


def _lift32(job):
    path, pfx, base, out, sdk, min_ios, dev_dir = job
    folder = out + ".a64"
    cs, msg, count = lift_cache.lift32(path, pfx, base, folder, out + ".ios.o", folder + ".ios.base",
                                       _guest_cc32(folder, sdk, min_ios), _ios_env(dev_dir))
    return job, cs, msg, count


def _compile_shard32(job):
    c, sdk, min_ios, dev_dir = job
    obj = c[:-2] + ".ios.o"
    k = buildcache.compile_guest(_guest_cc32(os.path.dirname(c), sdk, min_ios), c, obj, env=_ios_env(dev_dir))
    return c, obj, k.returncode, k.stderr[:3000], getattr(k, "reused", False)


def lift_and_compile_all_32(jobs):
    """Lift every 32-bit module, then compile all their C shards in one pool (a big .exe has hundreds of shards, so
    compiling per module left all but one core idle), then combine each module's shards into <out>.ios.o."""
    sdk_name = jobs[0][4][0] if jobs else ""
    to_compile = {}
    started = time.monotonic()
    sizes, workers = [os.path.getsize(job[0]) for job in jobs], build_jobs.start("translate", len(jobs), sdk_name)
    tell_modules(sizes, 0, workers)
    with ProcessPoolExecutor(max_workers=workers) as ex:
        for n, (job, shards, msg, count) in enumerate(ex.map(_lift32, jobs), 1):
            tell_modules(sizes, n, workers)
            buildcache.stats.module(msg)
            if shards is None:
                buildcache.stats.counts["c_reused"] += count
            print(msg, flush=True)
            if shards is not None:
                to_compile[job] = shards
    buildcache.stats.elapsed("translate", started)
    started = time.monotonic()
    shard_jobs = [(c, job[4], job[5], job[6]) for job, cs in to_compile.items() for c in cs]
    failed = set()
    if shard_jobs:
        workers = build_jobs.start("compile", len(shard_jobs), sdk_name)
        print(f"Compiling {len(shard_jobs)} lifted C files on {workers} workers…", flush=True)
        owner = {c: job for job, cs in to_compile.items() for c in cs}
        with ProcessPoolExecutor(max_workers=workers) as ex:
            for c, obj, rc, err, reused in ex.map(_compile_shard32, shard_jobs):
                buildcache.stats.part(reused)
                if rc:
                    job = owner[c]
                    if job not in failed:
                        print(f"COMPILE FAILED {c}\n{err}", flush=True)
                    failed.add(job)
    buildcache.stats.elapsed("compile", started)
    for job, cs in to_compile.items():
        if job in failed:
            continue
        path, pfx, base, out, sdk, min_ios, dev_dir = job
        objs = [c[:-2] + ".ios.o" for c in cs]
        k = subprocess.run(_ios_cc(sdk, min_ios) + ["-r", "-nostdlib", "-o", out + ".ios.o"] + objs,
                           capture_output=True, text=True, env=_ios_env(dev_dir))
        if k.returncode:
            print(f"COMBINE FAILED {path}\n{k.stderr[:3000]}", flush=True)
            continue
        with open(out + ".a64.ios.base", "w") as f:
            f.write(f"{hex(base)}:{min_ios}:{sdk}:{game_data.sha256(path)}")
        lift_cache.combined32(path, pfx, base, out + ".a64", out + ".ios.o",
                              _guest_cc32(out + ".a64", sdk, min_ios), _ios_env(dev_dir), len(cs))


def detect_steam_appid(gamedir):
    txt = os.path.join(gamedir, "steam_appid.txt")
    if os.path.isfile(txt):
        m = re.search(r"\d+", open(txt, errors="replace").read())
        if m:
            return int(m.group(0))
    r = subprocess.run([sys.executable, "-I", "-B", os.path.join(HERE, "tools", "steam_appid.py"), gamedir],
                       capture_output=True, text=True)
    if r.returncode == 0 and r.stdout.strip().isdigit():
        return int(r.stdout.strip())
    return 0


def steam_tables():
    """Makes Valve's tables for Transplant's Steam support, if they are not there yet. Returns their folder."""
    r = subprocess.run([sys.executable, "-I", "-B", os.path.join(HERE, "tools", "steam_sdk.py")], capture_output=True, text=True)
    if r.returncode:
        said = (r.stdout.strip() or r.stderr.strip() or "no answer").splitlines()[-1].removeprefix("FAILED: ")
        raise SystemExit(f"Transplant's Steam support could not be prepared: {said}")
    return steam_sdk.folder()


def confirm_owner(steam_appid, helper_dir, gamedir):
    """Steam on this Mac confirms that the signed-in account owns the game and says which add-ons, and SteamProfile.plist tells the app."""
    r = subprocess.run([sys.executable, "-I", "-B", "-u", os.path.join(HERE, "tools", "steam_ios_helper.py"),
                        "--app-id", str(steam_appid), "--out-dir", helper_dir, "--game-dir", gamedir, "--provision"])
    if r.returncode:
        raise SystemExit("Steam did not confirm that this account owns the game")


def write_manifest(outdir, app_name, bundle_id, exe_name, regs, jobs, steam_appid, movies_dir_name, launch_args=""):
    manifest_path = os.path.join(outdir, "ios_manifest.c")
    try:
        sizes = json.load(gzip.open(os.path.join(HERE, "tools", "apiargs.json.gz"), "rt"))
    except OSError:
        sizes = {}
    mine = {n.lower() for n, *_ in regs}
    rows = set()
    for dll, names in daisy_build.os_imports([j[0] for j in jobs]).items():
        if dll in mine:
            continue
        b = dll.rsplit(".", 1)[0]
        t = sizes.get(b, {})
        for n in names:
            if n in t:
                rows.add((b, n, t[n]))
            elif b == "libcef" and n in {"cef_initialize", "cef_shutdown", "cef_do_message_loop_work",
                                         "cef_register_scheme", "cef_browser_create_sync"}:
                # Old CEF exports are caller-clean. When the browser was left out,
                # let its caller handle an unavailable browser (false/null).
                rows.add((b, n, 0))
            elif daisy_build.crt_family(b):
                rows.add((b, n, 0))
    with open(manifest_path, "w") as f:
        f.write('#include "pe2.h"\n')
        for _, p, _, _ in regs:
            f.write(f"extern const pe2_moddesc {p}_mod;\n")
        f.write("const pe2_modreg pe2_modules[] = {\n")
        for n, p, sz, rel in regs:
            f.write(f'    {{{c_str(n)}, &{p}_mod, {sz:#x}, {c_str(rel)}}},\n')
        f.write("    {0, 0, 0, 0}\n};\n")
        f.write(f'const char *pe2_program_exe = {c_str(exe_name)};\n')
        f.write("const pe2_apiarg pe2_api_args[] = {\n")
        for b, n, k in sorted(rows):
            f.write(f'    {{{c_str(b)}, {c_str(n)}, {k}}},\n')
        f.write(f"    {{0, 0, 0}}\n}};\nconst uint32_t pe2_napi_args = {len(rows)};\n")
        f.write(f'const char *pe2_ios_app_name = {c_str(app_name)};\n')
        f.write(f"const uint32_t pe2_ios_steam_appid = {steam_appid}u;\n")
        f.write(f'const char *pe2_ios_movies_dir = {c_str(movies_dir_name)};\n')
        f.write(f'const char *pe2_ios_bundle_id = {c_str(bundle_id)};\n')
        f.write(f'const char *pe2_ios_args = {c_str(launch_args)};\n')
    return manifest_path


def write_info_plist(outdir, app_name, bundle_id, steam_appid, display_name=None, build_number=1,
                     app_version="1.0", touch_input="xinput", menu_escape=False, catalyst=False, tap_pointer=0,
                     program="", controls="", starter=()):
    plist = {
        "CFBundleDevelopmentRegion": "$(DEVELOPMENT_LANGUAGE)",
        "CFBundleDisplayName": display_name or app_name,
        "CFBundleExecutable": "$(EXECUTABLE_NAME)",
        "CFBundleIdentifier": "$(PRODUCT_BUNDLE_IDENTIFIER)",
        "CFBundleInfoDictionaryVersion": "6.0",
        "CFBundleName": "$(PRODUCT_NAME)",
        "CFBundlePackageType": "APPL",
        "CFBundleShortVersionString": app_version,
        "CFBundleVersion": str(build_number),
        "LSRequiresIPhoneOS": True,
        "UIApplicationSceneManifest": {
            "UIApplicationSupportsMultipleScenes": False,
            "UISceneConfigurations": {
                "UIWindowSceneSessionRoleApplication": [
                    {
                        "UISceneConfigurationName": "Default Configuration",
                        "UISceneDelegateClassName": "DaisySceneDelegate",
                    }
                ]
            },
        },
        "UIApplicationSupportsIndirectInputEvents": True,
        "UIFileSharingEnabled": True,
        "LSSupportsOpeningDocumentsInPlace": True,
        "UIRequiresFullScreen": True,
        "CADisableMinimumFrameDurationOnPhone": True,       # 40 pictures a second, which only a 120 Hz screen shows evenly
        "LSApplicationCategoryType": "public.app-category.games",
        "LSSupportsGameMode": True,                         # iOS gives a game more of the device while it is in front
        "GCSupportsGameMode": True,
        "UIStatusBarHidden": True,
        "UILaunchScreen": {},
        "UISupportedInterfaceOrientations": [
            "UIInterfaceOrientationLandscapeLeft",
            "UIInterfaceOrientationLandscapeRight",
            "UIInterfaceOrientationPortrait",
        ],
        "UISupportedInterfaceOrientations~ipad": [
            "UIInterfaceOrientationLandscapeLeft",
            "UIInterfaceOrientationLandscapeRight",
            "UIInterfaceOrientationPortrait",
            "UIInterfaceOrientationPortraitUpsideDown",
        ],
    }
    plist["UTImportedTypeDeclarations"] = [{
        "UTTypeIdentifier": "local.daisy.asset-mod",
        "UTTypeDescription": "DAISY asset mod",
        "UTTypeConformsTo": ["public.zip-archive"],
        "UTTypeTagSpecification": {"public.filename-extension": ["daisymod"]},
    }]
    if catalyst:
        del plist["LSRequiresIPhoneOS"]
    if menu_escape:
        plist["DaisyMenuEscape"] = True
    if touch_input != "xinput":
        plist["DaisyTouchInput"] = touch_input
    if program:
        plist["DaisyProgram"] = os.path.basename(program)       # ios/ControlProfiles.m knows some games by it
    if controls:
        plist["DaisyControlsStart"] = controls
    if starter:
        plist["DaisyStarterOptions"] = list(starter)            # before the player's own (ios/LaunchOptions.h)
    if tap_pointer:
        plist["DaisyTapPointer"] = float(tap_pointer)
    if steam_appid:
        plist["NSLocalNetworkUsageDescription"] = f"Connect to the paired Mac for {app_name}'s Steam verification."
        plist["NSAppTransportSecurity"] = {"NSAllowsLocalNetworking": True}
    path = os.path.join(outdir, "Info.plist")
    with open(path, "wb") as f:
        plistlib.dump(plist, f, fmt=plistlib.FMT_XML)
    return path


HOST_DEFINES = ["DAISY_TOUCH_CONTROLLER=1", "DAISY_MODS=1", "DAISY_ZIP=1", "DAISY_IOS_DIAGNOSTICS=1"]
# ios/ files of a 64-bit app and their flags. tools/rebuild_ios.py brings an older project up to this list.
HOST64 = [("AppHost64.m", ""), ("TouchController.m", ""), ("Diagnostics.m", ""), ("Background.m", ""), ("MacWindow.m", ""), ("PerfMonitor.m", "-O2"), ("SteamProfile.m", ""),
          ("seed_data.m", ""), ("game_import.m", "-O2"), ("Mods.m", "-O2"), ("ModPackage.m", "-O2"),
          ("ModsUI.m", "-O2"), ("zip_stream.m", "-O2"), ("zip_blocks.c", "-O2"),
          ("GameSource.m", ""), ("Launcher.m", ""), ("PadMenu.m", ""),
          ("ControlProfiles.m", ""), ("ControlsUI.m", ""), ("TouchDeck.m", "")]
# what a game can start with until the player chooses something else (ios/ControlProfiles.h, the presets of ios/TouchDeck.m)
CONTROLS = ("mouse", "wasd", "both")


def _uid(seed):
    return hashlib.sha1(seed.encode("utf-8")).hexdigest()[:24].upper()


def _pbx_str(s):
    if re.fullmatch(r"[A-Za-z0-9_./$]+", s):
        return s
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'


def write_xcodeproj(outdir, app_name, bundle_id, min_ios, device_family, team_id,
                    sources, resources, guest_lib, runtime_dir, ios_dir,
                    extra_frameworks=None, extra_header_paths=None, preproc_defs=None,
                    other_ldflags=None, supported_platforms="iphoneos", sdk_guest_libs=None,
                    sdkroot="iphoneos", build_number=1, app_version="1.0", embedded=(), build_settings=None, helpers=(), listens=False, sdk_flags=None):
    """sdk_flags: {sdk: linker flags} for that one, where the project has more than one"""
    proj_dir = os.path.join(outdir, f"{app_name}.xcodeproj")
    os.makedirs(proj_dir, exist_ok=True)

    root_id = _uid("project")
    main_grp = _uid("group:main")
    prod_grp = _uid("group:products")
    src_grp = _uid("group:sources")
    res_grp = _uid("group:resources")
    fw_grp = _uid("group:frameworks")
    target_id = _uid("target:app")
    app_prod_id = _uid("product:app")
    src_phase = _uid("phase:sources")
    fw_phase = _uid("phase:frameworks")
    res_phase = _uid("phase:resources")
    proj_cfg_list = _uid("cfglist:project")
    tgt_cfg_list = _uid("cfglist:target")
    proj_dbg, proj_rel = _uid("cfg:proj:Debug"), _uid("cfg:proj:Release")
    tgt_dbg, tgt_rel = _uid("cfg:tgt:Debug"), _uid("cfg:tgt:Release")

    file_refs = []
    build_files = []
    src_ref_ids, src_bf_ids = [], []
    res_ref_ids, res_bf_ids = [], []
    fw_ref_ids, fw_bf_ids = [], []

    def add_file(rel_or_abs, kind, group_list, bf_list, extra_settings=None, source_tree="<group>"):
        fid = _uid(f"file:{rel_or_abs}")
        bid = _uid(f"build:{rel_or_abs}")
        name = os.path.basename(rel_or_abs)
        file_refs.append((fid, name, rel_or_abs, kind, source_tree))
        group_list.append(fid)
        if bf_list is not None:
            build_files.append((bid, fid, name, extra_settings))
            bf_list.append(bid)
        return fid

    for src_path, flags in sources:
        rel = os.path.relpath(src_path, outdir)
        ext = os.path.splitext(src_path)[1].lower()
        ftype = "sourcecode.c.objc" if ext == ".m" else ("sourcecode.asm" if ext == ".s" else "sourcecode.c.c")
        settings = f'COMPILER_FLAGS = {_pbx_str(flags)}; ' if flags else None
        add_file(rel, ftype, src_ref_ids, src_bf_ids, extra_settings=settings)

    for res_path, is_folder in resources:
        rel = os.path.relpath(res_path, outdir)
        ftype = "folder" if is_folder else ("text.plist.xml" if res_path.endswith(".plist") else "file")
        if res_path.endswith(".xcassets"):
            ftype = "folder.assetcatalog"
        elif res_path.endswith(".icon"):
            ftype = "folder.iconcomposer.icon"
        add_file(rel, ftype, res_ref_ids, res_bf_ids)

    add_file("Info.plist", "text.plist.xml", res_ref_ids, None)

    if guest_lib and not sdk_guest_libs:
        guest_rel = os.path.relpath(guest_lib, outdir)
        add_file(guest_rel, "archive.ar", fw_ref_ids, fw_bf_ids)
    for fw in IOS_FRAMEWORKS + list(extra_frameworks or []):
        add_file(f"System/Library/Frameworks/{fw}.framework", "wrapper.framework",
                 fw_ref_ids, fw_bf_ids, source_tree="SDKROOT")
    add_file("usr/lib/libz.tbd", "sourcecode.text-based-dylib-definition",
             fw_ref_ids, fw_bf_ids, source_tree="SDKROOT")

    emb_phase, emb_bf_ids = _uid("phase:embed"), []
    for lib in embedded:            # copied to Frameworks and signed with the app
        add_file(os.path.relpath(lib, outdir), "compiled.mach-o.dylib", fw_ref_ids, emb_bf_ids,
                 extra_settings="ATTRIBUTES = (CodeSignOnCopy, ); ")

    # Programs that a Mac app starts, and their libraries, signed before (shader_converter). None of it is linked.
    help_phases = []
    for place in sorted({p for _, p in helpers}):
        ids = []
        for path in (h for h, p in helpers if p == place):
            add_file(os.path.relpath(path, outdir), "compiled.mach-o.dylib" if path.endswith(".dylib") else "compiled.mach-o.executable",
                     fw_ref_ids, ids, extra_settings="ATTRIBUTES = (CodeSignOnCopy, ); ")
        help_phases.append((_uid("phase:" + place), place, ids))

    rt_rel = os.path.relpath(runtime_dir, outdir)
    rt_a64_rel = os.path.relpath(os.path.join(runtime_dir, "arm64"), outdir)
    ios_rel = os.path.relpath(ios_dir, outdir)
    dev_fam = "2" if device_family == "ipad" else "1,2"
    catalyst = supported_platforms == "maccatalyst"

    def render_settings(d):
        lines = []
        for k, v in d.items():
            if isinstance(v, list):
                # Xcode splits each list entry on whitespace, also that of a path it puts in for $(SRCROOT). A game's folder has
                # its title as a name, so quote every entry with a path or a space.
                items = ", ".join(_pbx_str(f'"{x}"' if re.search(r"\s|\$\(SRCROOT\)", x) and not x.startswith('"') else x) for x in v)
                lines.append(f"\t\t\t\t{_pbx_str(k)} = ({items});")
            else:
                lines.append(f"\t\t\t\t{_pbx_str(k)} = {_pbx_str(str(v))};")
        return "\n".join(lines)

    hdr_paths = ["$(inherited)"]
    for hp in [*(extra_header_paths or []), steam_sdk.folder()]:
        hdr_paths.append(f"$(SRCROOT)/{os.path.relpath(hp, outdir)}")
    hdr_paths += [f"$(SRCROOT)/{rt_a64_rel}", f"$(SRCROOT)/{rt_rel}", f"$(SRCROOT)/{ios_rel}"]

    common_target = {
        "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon",
        "CLANG_ENABLE_OBJC_ARC": "YES",
        "CODE_SIGN_STYLE": "Automatic",
        "CURRENT_PROJECT_VERSION": str(build_number),
        "ENABLE_DEBUG_DYLIB": "NO",
        "GCC_PREPROCESSOR_DEFINITIONS": ["$(inherited)"] + HOST_DEFINES + list(
            preproc_defs if preproc_defs is not None else ["PE2_IOS_GDI=1", "DAISY_EXTERNAL_GUEST_WINDOW=1"]
        ),
        "HEADER_SEARCH_PATHS": hdr_paths,
        "INFOPLIST_FILE": "Info.plist",
        "IPHONEOS_DEPLOYMENT_TARGET": min_ios,
        "LD_RUNPATH_SEARCH_PATHS": ["$(inherited)", "@executable_path/Frameworks"],
        "LIBRARY_SEARCH_PATHS": ["$(inherited)", "$(SRCROOT)"],
        "MARKETING_VERSION": app_version,
        "OTHER_LDFLAGS": ["$(inherited)", *buildcache.LINK_GUEST] + list(
            other_ldflags if other_ldflags is not None else ["-Wl,-U,_pe2_layer_trace", "-Wl,-U,_pe2_present_surface"]
        ),
        "PRODUCT_BUNDLE_IDENTIFIER": bundle_id,
        "PRODUCT_NAME": "$(TARGET_NAME)",
        "SDKROOT": sdkroot,
        "SUPPORTED_PLATFORMS": supported_platforms,
        "TARGETED_DEVICE_FAMILY": dev_fam,
    } | (build_settings or {})
    if catalyst:
        # 6 is the Mac's own scale. An iPad app on a Mac is drawn at 77 percent, which softens a game's picture.
        common_target.update({
            "SDKROOT": "iphoneos", "SUPPORTED_PLATFORMS": "iphoneos", "SUPPORTS_MACCATALYST": "YES",
            "SUPPORTS_MAC_DESIGNED_FOR_IPHONE_IPAD": "NO", "DERIVE_MACCATALYST_PRODUCT_BUNDLE_IDENTIFIER": "NO",
            "TARGETED_DEVICE_FAMILY": "2,6", "ARCHS": "arm64", "CODE_SIGN_ENTITLEMENTS": "Mac.entitlements",
        })
        sdkroot = "iphoneos"
        with open(os.path.join(outdir, "Mac.entitlements"), "wb") as f:
            # A library signed for this Mac only has no team, and the hardened runtime then loads none of the app's own either
            own = {"com.apple.security.cs.disable-library-validation": True} if embedded else {}
            if listens:     # bind and listen, also on this Mac's own address: libcurl looks up names with such a pair of sockets
                own["com.apple.security.network.server"] = True
            plistlib.dump(CATALYST_ENTITLEMENTS | own, f)
    if "iphonesimulator" in supported_platforms:
        common_target["ARCHS[sdk=iphonesimulator*]"] = "arm64"
        common_target["EXCLUDED_ARCHS[sdk=iphonesimulator*]"] = "x86_64"
    if sdk_guest_libs:
        for sdk_key, lib_path in sdk_guest_libs.items():
            rel_lib = os.path.relpath(lib_path, outdir)
            common_target[f"OTHER_LDFLAGS[sdk={sdk_key}*]"] = [
                "$(inherited)", *buildcache.LINK_GUEST,         # the project's, not those above: this is in place of them
                "-force_load", f"$(SRCROOT)/{rel_lib}",         # not with -Wl, which a comma in the path would split
                *(sdk_flags or {}).get(sdk_key, []),
            ]
    if team_id:
        common_target["DEVELOPMENT_TEAM"] = team_id

    dbg_target = dict(common_target, GCC_OPTIMIZATION_LEVEL="1")
    rel_target = dict(common_target, GCC_OPTIMIZATION_LEVEL="s")

    out = ["// !$*UTF8*$!", "{", "\tarchiveVersion = 1;", "\tclasses = {};", "\tobjectVersion = 56;", "\tobjects = {"]

    out.append("/* Begin PBXBuildFile section */")
    for bid, fid, name, extra in build_files:
        sett = f" settings = {{{extra}}};" if extra else ""
        out.append(f"\t\t{bid} /* {name} */ = {{isa = PBXBuildFile; fileRef = {fid} /* {name} */;{sett} }};")
    out.append("/* End PBXBuildFile section */")

    copies = ([(emb_phase, "Embed Libraries", "", 10, emb_bf_ids)] if emb_bf_ids else []) + [
        (phase, "Copy " + place, "Contents/" + place, 1, ids) for phase, place, ids in help_phases]
    if copies:
        out.append("/* Begin PBXCopyFilesBuildPhase section */")
        for phase, title, path, place, ids in copies:
            out.append(f"\t\t{phase} /* {title} */ = {{\n\t\t\tisa = PBXCopyFilesBuildPhase;\n\t\t\tbuildActionMask = 2147483647;\n"
                       f"\t\t\tdstPath = \"{path}\";\n\t\t\tdstSubfolderSpec = {place};\n\t\t\tfiles = (\n"
                       + "".join(f"\t\t\t\t{x},\n" for x in ids)
                       + f"\t\t\t);\n\t\t\tname = \"{title}\";\n\t\t\trunOnlyForDeploymentPostprocessing = 0;\n\t\t}};")
        out.append("/* End PBXCopyFilesBuildPhase section */")

    out.append("/* Begin PBXFileReference section */")
    out.append(f"\t\t{app_prod_id} /* {app_name}.app */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = {_pbx_str(app_name + '.app')}; sourceTree = BUILT_PRODUCTS_DIR; }};")
    for fid, name, path, kind, stree in file_refs:
        out.append(f"\t\t{fid} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = {kind}; name = {_pbx_str(name)}; path = {_pbx_str(path)}; sourceTree = {_pbx_str(stree)}; }};")
    out.append("/* End PBXFileReference section */")

    out.append("/* Begin PBXFrameworksBuildPhase section */")
    out.append(f"\t\t{fw_phase} /* Frameworks */ = {{\n\t\t\tisa = PBXFrameworksBuildPhase;\n\t\t\tbuildActionMask = 2147483647;\n\t\t\tfiles = (\n"
               + "".join(f"\t\t\t\t{x},\n" for x in fw_bf_ids)
               + "\t\t\t);\n\t\t\trunOnlyForDeploymentPostprocessing = 0;\n\t\t};")
    out.append("/* End PBXFrameworksBuildPhase section */")

    out.append("/* Begin PBXGroup section */")
    def grp(gid, name, children):
        return (f"\t\t{gid} /* {name} */ = {{\n\t\t\tisa = PBXGroup;\n\t\t\tchildren = (\n"
                + "".join(f"\t\t\t\t{c},\n" for c in children)
                + f"\t\t\t);\n\t\t\tname = {_pbx_str(name)};\n\t\t\tsourceTree = \"<group>\";\n\t\t}};")
    out.append(grp(main_grp, "Main", [src_grp, res_grp, fw_grp, prod_grp]))
    out.append(grp(src_grp, "Sources", src_ref_ids))
    out.append(grp(res_grp, "Resources", res_ref_ids))
    out.append(grp(fw_grp, "Frameworks", fw_ref_ids))
    out.append(grp(prod_grp, "Products", [app_prod_id]))
    out.append("/* End PBXGroup section */")

    out.append("/* Begin PBXNativeTarget section */")
    out.append(
        f"\t\t{target_id} /* {app_name} */ = {{\n"
        f"\t\t\tisa = PBXNativeTarget;\n"
        f"\t\t\tbuildConfigurationList = {tgt_cfg_list};\n"
        f"\t\t\tbuildPhases = (\n\t\t\t\t{src_phase},\n\t\t\t\t{fw_phase},\n\t\t\t\t{res_phase},\n"
        + "".join(f"\t\t\t\t{c[0]},\n" for c in copies) + f"\t\t\t);\n"
        f"\t\t\tbuildRules = ();\n\t\t\tdependencies = ();\n"
        f"\t\t\tname = {_pbx_str(app_name)};\n"
        f"\t\t\tproductName = {_pbx_str(app_name)};\n"
        f"\t\t\tproductReference = {app_prod_id};\n"
        f'\t\t\tproductType = "com.apple.product-type.application";\n'
        f"\t\t}};"
    )
    out.append("/* End PBXNativeTarget section */")

    out.append("/* Begin PBXProject section */")
    out.append(
        f"\t\t{root_id} /* Project object */ = {{\n"
        f"\t\t\tisa = PBXProject;\n"
        f"\t\t\tbuildConfigurationList = {proj_cfg_list};\n"
        f'\t\t\tcompatibilityVersion = "Xcode 14.0";\n'
        f"\t\t\tdevelopmentRegion = en;\n"
        f"\t\t\thasScannedForEncodings = 0;\n"
        f"\t\t\tknownRegions = (en, Base);\n"
        f"\t\t\tmainGroup = {main_grp};\n"
        f"\t\t\tproductRefGroup = {prod_grp};\n"
        f'\t\t\tprojectDirPath = "";\n\t\t\tprojectRoot = "";\n'
        f"\t\t\ttargets = (\n\t\t\t\t{target_id},\n\t\t\t);\n"
        f"\t\t}};"
    )
    out.append("/* End PBXProject section */")

    out.append("/* Begin PBXResourcesBuildPhase section */")
    out.append(f"\t\t{res_phase} /* Resources */ = {{\n\t\t\tisa = PBXResourcesBuildPhase;\n\t\t\tbuildActionMask = 2147483647;\n\t\t\tfiles = (\n"
               + "".join(f"\t\t\t\t{x},\n" for x in res_bf_ids)
               + "\t\t\t);\n\t\t\trunOnlyForDeploymentPostprocessing = 0;\n\t\t};")
    out.append("/* End PBXResourcesBuildPhase section */")

    out.append("/* Begin PBXSourcesBuildPhase section */")
    out.append(f"\t\t{src_phase} /* Sources */ = {{\n\t\t\tisa = PBXSourcesBuildPhase;\n\t\t\tbuildActionMask = 2147483647;\n\t\t\tfiles = (\n"
               + "".join(f"\t\t\t\t{x},\n" for x in src_bf_ids)
               + "\t\t\t);\n\t\t\trunOnlyForDeploymentPostprocessing = 0;\n\t\t};")
    out.append("/* End PBXSourcesBuildPhase section */")

    out.append("/* Begin XCBuildConfiguration section */")
    proj_common = {"ALWAYS_SEARCH_USER_PATHS": "NO", "CLANG_ENABLE_MODULES": "YES", "SDKROOT": sdkroot}
    for cid, cname, sett in [
        (proj_dbg, "Debug", proj_common),
        (proj_rel, "Release", proj_common),
        (tgt_dbg, "Debug", dbg_target),
        (tgt_rel, "Release", rel_target),
    ]:
        out.append(f"\t\t{cid} /* {cname} */ = {{\n\t\t\tisa = XCBuildConfiguration;\n\t\t\tbuildSettings = {{\n"
                   + render_settings(sett) + f"\n\t\t\t}};\n\t\t\tname = {cname};\n\t\t}};")
    out.append("/* End XCBuildConfiguration section */")

    out.append("/* Begin XCConfigurationList section */")
    for lid, d_id, r_id in [(proj_cfg_list, proj_dbg, proj_rel), (tgt_cfg_list, tgt_dbg, tgt_rel)]:
        out.append(f"\t\t{lid} = {{\n\t\t\tisa = XCConfigurationList;\n\t\t\tbuildConfigurations = (\n"
                   f"\t\t\t\t{d_id},\n\t\t\t\t{r_id},\n\t\t\t);\n\t\t\tdefaultConfigurationIsVisible = 0;\n"
                   f"\t\t\tdefaultConfigurationName = Release;\n\t\t}};")
    out.append("/* End XCConfigurationList section */")

    out.append("\t};")
    out.append(f"\trootObject = {root_id} /* Project object */;")
    out.append("}")

    pbx_path = os.path.join(proj_dir, "project.pbxproj")
    with open(pbx_path, "w", encoding="utf-8") as f:
        f.write("\n".join(out) + "\n")

    schemes_dir = os.path.join(proj_dir, "xcshareddata", "xcschemes")
    os.makedirs(schemes_dir, exist_ok=True)
    x_name = app_name.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace('"', "&quot;")
    ref = (
        f'            <BuildableReference\n'
        f'               BuildableIdentifier = "primary"\n'
        f'               BlueprintIdentifier = "{target_id}"\n'
        f'               BuildableName = "{x_name}.app"\n'
        f'               BlueprintName = "{x_name}"\n'
        f'               ReferencedContainer = "container:{x_name}.xcodeproj">\n'
        f'            </BuildableReference>'
    )
    scheme_xml = f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme
   LastUpgradeVersion = "1600"
   version = "1.3">
   <BuildAction
      parallelizeBuildables = "YES"
      buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry
            buildForTesting = "YES"
            buildForRunning = "YES"
            buildForProfiling = "YES"
            buildForArchiving = "YES"
            buildForAnalyzing = "YES">
{ref}
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      shouldUseLaunchSchemeArgsEnv = "YES">
      <MacroExpansion>
{ref}
      </MacroExpansion>
   </TestAction>
   <LaunchAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      launchStyle = "0"
      useCustomWorkingDirectory = "NO"
      ignoresPersistentStateOnLaunch = "NO"
      debugDocumentVersioning = "YES"
      debugServiceExtension = "internal"
      allowLocationSimulation = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
{ref}
      </BuildableProductRunnable>
   </LaunchAction>
   <ProfileAction
      buildConfiguration = "Release"
      shouldUseLaunchSchemeArgsEnv = "YES"
      savedToolIdentifier = ""
      useCustomWorkingDirectory = "NO"
      debugDocumentVersioning = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
{ref}
      </BuildableProductRunnable>
   </ProfileAction>
   <AnalyzeAction
      buildConfiguration = "Debug">
   </AnalyzeAction>
   <ArchiveAction
      buildConfiguration = "Release"
      revealArchiveInOrganizer = "YES">
   </ArchiveAction>
</Scheme>
"""
    with open(os.path.join(schemes_dir, f"{app_name}.xcscheme"), "w", encoding="utf-8") as f:
        f.write(scheme_xml)
    return proj_dir


def _compile_obj64(job):
    # rebuild_ios.py also calls this function and expects three fields.
    return _compile_part64(job)[:3]


def _compile_part64(job):
    src, obj, sdk_name, sdk_path, target_triple, dev_dir, extra_flags = job
    env = dict(os.environ)
    if dev_dir:
        env["DEVELOPER_DIR"] = dev_dir
    cmd = [
        "xcrun", "--sdk", xcrun_sdk(sdk_name), "clang",
        "-target", target_triple, "-isysroot", sdk_path,
        "-w", *GUEST_CPU,
    ] + extra_flags
    if os.path.basename(os.path.dirname(src)).endswith("_a64"):         # translated code
        r = buildcache.compile_guest(cmd, src, obj, env=env)
    else:
        r = subprocess.run(cmd + ["-c", src, "-o", obj], capture_output=True, text=True, env=env)
    reused = getattr(r, "reused", False) if os.path.basename(os.path.dirname(src)).endswith("_a64") else None
    return src, r.returncode, r.stderr, reused


def _gen_thunk64(job):
    src, out, sdk_path, min_ios, dev_dir = job
    env = dict(os.environ)
    if dev_dir:
        env["DEVELOPER_DIR"] = dev_dir
    cc_path = subprocess.run(["xcrun", "--sdk", "iphoneos", "--find", "clang"],
                             capture_output=True, text=True, env=env, check=True).stdout.strip()
    env["PATH"] = os.path.dirname(cc_path) + os.pathsep + env.get("PATH", "")
    cmd = [
        sys.executable, "-I", "-B", os.path.join(HERE, "tools", "a64thunks.py"),
        src, out,
        "-target", f"arm64-apple-ios{min_ios}",
        "-isysroot", sdk_path,
        "-I", HERE,
        "-I", os.path.join(HERE, "w64"),
        "-I", os.path.join(HERE, "runtime", "arm64"),
        "-I", steam_sdk.folder(),
    ]
    r = subprocess.run(cmd, capture_output=True, text=True, env=env)
    return src, out, r.returncode, r.stdout.strip(), r.stderr.strip()


def bases64(sizes, sdk, base=None):
    """One base address for each module, in order. For an iPhone from the top of its addresses, each below the one before. So
    a module that is added at the end moves no other one, and their translated and compiled code stays good."""
    room = [(n + 0x2ffffff) & ~0xffffff for n in sizes]
    if base is None:
        # The usual 32 MiB of padding per image alone can exhaust the device
        # range for modular games. Keep existing layouts if they fit. For an
        # otherwise impossible build, reduce padding first. Hundreds of small
        # plug-ins may need closer alignment too. Keep at least 64 KiB free.
        base = MAC_BASE64
        if sdk == "iphoneos":
            for alignment in (16 << 20, 1 << 20):
                if sum(room) <= DEVICE_TOP64 - DEVICE_FLOOR64:
                    break
                room = [(n + 0x10000 + alignment - 1) & -alignment for n in sizes]
            if DEVICE_TOP64 - sum(room) < DEVICE_FLOOR64:
                raise SystemExit(f"The modules need {sum(room):#x} bytes of addresses, more than an iOS app has free")
            return [DEVICE_TOP64 - sum(room[:i + 1]) for i in range(len(room))]
    return [base + sum(room[:i]) for i in range(len(room))]


def rooms64(size, sdk):
    """How far the next module may be, the widest first: more modules fit an iPhone's addresses with less between them."""
    wide = (size + 0x2ffffff) & ~0xffffff
    return [wide, *((size + 0x10000 + k - 1) & -k for k in (16 << 20, 1 << 20))] if sdk == "iphoneos" else [wide]


def settled64(record, names):
    """bases64 for a game that remembers where its modules are (tools/module_places.py). names: of the modules that move"""
    def bases(sizes, sdk):
        phone = sdk == "iphoneos"
        low, high = (DEVICE_FLOOR64, DEVICE_TOP64) if phone else (MAC_BASE64, MAC_BASE64 + (1 << 38))
        return record.settle(sdk, names, sizes, lambda: bases64(sizes, sdk), lambda n: rooms64(n, sdk), low, high, down=phone, least=0x10000)
    return bases


def keep64(record, names, sizes, at):
    sdk = "iphoneos" if all(DEVICE_FLOOR64 <= a < DEVICE_TOP64 for a in at) else "maccatalyst"
    record.keep(sdk, names, sizes, at, lambda n: rooms64(n, sdk), DEVICE_TOP64 if sdk == "iphoneos" else MAC_BASE64 + (1 << 38))


def layout64(sdk, files, regs, moves, sizes, kept64, lift=None, missing=None, bases=bases64):
    """Where a game's modules are: an iPhone's addresses also for a Mac Catalyst app, so that both use the same translated and
    compiled code. A game that already has code for the Mac's own addresses, such as from the desktop build, stays there while
    that leaves the least to compile. It needs most of the game compiled for it: after an update a few files that did not change
    must not decide, or an iPhone's build compiles everything once more. kept64: whether a translation is kept, lift: translates
    for a layout, missing: how many parts of it have to be compiled. bases: the addresses for a system. Returns (the address of each module or None, what to say)"""
    def place(system):
        at = iter(bases(sizes, system))
        return tuple(next(at) if m else None for m in moves)
    ways, own = {}, None
    try:
        both = place("iphoneos")
        ways[both] = "the same for a Mac and an iPhone or iPad, so a build for one uses the other's code"
    except SystemExit:
        if sdk != "maccatalyst":
            raise
    if sdk == "maccatalyst":
        own = place("maccatalyst")
        ways.setdefault(own, "the Mac's own, for which this game is already compiled" if ways else
                        "the Mac's own. An iPhone has no room for these modules")
    kept = {at: sum(kept64(f, r, b) for f, r, b in zip(files, regs, at)) for at in ways} if len(ways) > 1 else {}
    if own in kept and kept[own] * 2 < sum(map(bool, moves)):
        del kept[own]
    most = max(kept.values(), default=0)
    # one that a stopped build left half done would have to be translated only to be counted
    likely = sorted((at for at in kept if most and kept[at] * 10 >= most * 9), key=lambda at: -kept[at]) or list(ways)[:1]
    best, least, all_of = likely[0], None, {}
    if lift and (len(likely) > 1 or best == own and len(ways) > 1):
        for at in likely:
            parts = lift(at)
            left, all_of[at] = missing(parts), len(parts)
            if least is None or left < least:
                best, least = at, left
            if not left:
                break
        if best == own and least * 2 > all_of[own]:       # translated, but a build was stopped before it compiled much
            best = both
    return best, ways[best]


def _missing_part64(job):
    src, sdk, min_ios, dev_dir = job
    return not buildcache.ready(_guest_cc64(sdk, min_ios), src, env=_ios_env(dev_dir))


def unbuilt64(gamedir, built):
    """64-bit DLLs of the game that are not translated: the program cannot load them on iOS."""
    left = []
    for root, _, names in os.walk(gamedir):
        for n in sorted(names):
            path = os.path.join(root, n)
            if n.lower().endswith(".dll") and n.lower() not in built:
                try:
                    if is_pe64(path):
                        left.append(os.path.relpath(path, gamedir))
                except (OSError, ValueError, struct.error):
                    pass
    return left


def mods_source(regs, standins=()):
    """mods.c: the modules in the order the app loads them. The program is last."""
    return "".join([
        '#include "w64/w64.h"\n',
        "const char *const app_standins[] = {" + "".join(f"{c_str(x)}, " for x in standins) + "0};\n",
        *(f"extern const w64_mod {r}_mod;\n" for r in regs),
        "const w64_mod *const app_mods[] = {" + ", ".join(f"&{r}_mod" for r in regs) + ", 0};\n",
        "const void *const app_late[] = {0};\n",
        "typedef struct { const w64_mod *m; const void *code; const uint8_t *img; } a64_reg;\n",
        *(f"extern const char {r}a_mod[]; extern const uint8_t {r}_img[];\n" for r in regs),
        "const a64_reg app_a64[] = {" + ", ".join(f"{{&{r}_mod, {r}a_mod, {r}_img}}" for r in regs) + ", {0}};\n"])


def smaller_regions(path, src_dir):
    """A Unity player that fits a phone's addresses (tools/unity_regions.py): (the file to translate, what to say)."""
    if os.path.basename(path).lower() != "unityplayer.dll":
        return path, ""
    import unity_regions
    try:
        with open(path, "rb") as f:
            new = unity_regions.patch(f.read())
    except unity_regions.Unknown as e:
        return path, f"warning: UnityPlayer.dll reserves addresses in 256 MB regions, which may not fit a phone: {e}\n"
    path = os.path.join(src_dir, "smaller", os.path.basename(path))
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(new)
    return path, f"UnityPlayer.dll: regions of {1 << unity_regions.NEW >> 20} MB, to fit a phone's addresses\n"


def _lift64(job):
    path, pfx, b, src_dir = job[:4]
    path, note = smaller_regions(path, src_dir)
    return lift_cache.lift64(path, pfx, b, src_dir, note)


def provider_source(plan):
    lines = ['#include "w64/providers.h"']
    for label, names in (("paths", [m["path"] for m in plan["modules"]]), ("absent", plan["absent"])):
        lines.append(f"static const char *const {label}[] = {{" + "".join(c_str(n) + ", " for n in names) + "0};")
    proxy = [str(int(Path(m["path"]).name.lower() in variants64.ROUTABLE)) for m in plan["modules"]]
    lines.append("static const unsigned char proxy[] = {" + ", ".join(proxy) + "};")
    lines.append("const w64_providers daisy_providers64 = {paths, absent, proxy};")
    return "\n".join(lines) + "\n"


def unity_images(exe, folder):
    """Check a local unity_aot.sh output before signing code into a Catalyst app."""
    import unity
    game = unity.detect(exe)
    if (game.get("route"), game.get("flavour"), game.get("bits")) != ("aot", "bleedingedge", 64):
        raise SystemExit("DAISY_UNITY_AOT needs a 64-bit Unity MonoBleedingEdge player")
    root = Path(folder).resolve()
    manifest = root / "manifest.txt"
    if not manifest.is_file():
        raise SystemExit(f"Missing Unity AOT manifest: {manifest}")
    lines = manifest.read_text().splitlines()
    if (f"unity {game['version']}" not in lines
            or not any("arm64" in s.split()[1:] for s in lines if s.startswith("arches "))
            or not any({"jit", "interpreter"} <= set(s.split("=", 1)[-1].strip().split(","))
                       for s in lines if s.startswith("noexec --enable-minimal="))):
        raise SystemExit("Unity AOT needs a matching ARM64 runtime built without JIT or interpreter")
    hashes = {s[66:]: s[:64] for s in lines if s[64:66] == "  "}
    libs = [root / "runtime" / name for name in
            ("libmono-2.0.dylib", "libmonobdwgc-2.0.dylib", "libmonoboehm-2.0.dylib")
            if (root / "runtime" / name).is_file()]
    if len(libs) != 1:
        raise SystemExit("Unity AOT needs exactly one Mono runtime")
    helper = root / "runtime/libMonoPosixHelper.dylib"
    if helper.exists():
        libs.append(helper)
    managed = Path(game["folder"]) / game["managed"]
    assemblies = sorted(managed.glob("*.dll"))
    if not assemblies or {p.name for p in assemblies} != {p.name for p in (root / "managed").glob("*.dll")}:
        raise SystemExit("Unity AOT assembly list differs from the game")

    def digest(path):
        with path.open("rb") as f:
            return hashlib.file_digest(f, "sha256").hexdigest()

    for dll in assemblies:
        copy = root / "managed" / dll.name
        if digest(copy) != digest(dll):
            raise SystemExit(f"Unity AOT assembly changed: {dll.name}")
        libs.append(copy.with_suffix(".dll.dylib"))
    for path in libs:
        if not path.is_file() or digest(path) != hashes.get(str(path.relative_to(root))):
            raise SystemExit(f"Unity AOT library missing or changed: {path.name}")
    return list(map(str, libs))


def check_unity_providers(plan):
    """Leave discovered Windows Mono images in the layout, but never silently
    override an explicit replacement or exclusion with the embedded runtime."""
    if not plan:
        return
    if isinstance(plan, (str, os.PathLike)):
        plan = json.loads(Path(plan).read_text())
    reserved = {"mono-2.0-bdwgc.dll", "mono-2.0-sgen.dll", "mono.dll", "mono_bridge.dll"}
    def check(path):
        if variants64.key(path.replace("\\", "/")).split("/")[-1] in reserved:
            raise SystemExit(f"Unity AOT needs the native Mono bridge. Remove the conflicting file or provider choice for {path}")
    for path in (*plan.get("files", {}), *plan.get("absent", ()), *plan.get("host", ())):
        check(path)
    for path, mode in plan.get("choices", {}).items():
        if mode != "data" and not plan.get("unity_layout", {}).get(path, {}).get("automatic"):
            check(path)
    for module in plan.get("modules", ()):
        if module.get("supplied") or Path(module["path"]).name.lower() == "mono_bridge.dll":
            check(module["path"])


def unity_for_mac(exe, outdir, sdk, providers, env):
    """Only the Windows PE32+ Catalyst project links the native Mono bridge."""
    explicit = env.get("DAISY_UNITY_AOT")
    if explicit:
        if sdk != "maccatalyst":
            raise SystemExit("DAISY_UNITY_AOT requires a Mac build")
        check_unity_providers(providers)
        return unity_images(exe, explicit)
    if sdk != "maccatalyst":
        return []
    import unity_cache
    game = unity_cache.detect(exe)
    if not game:
        return []
    check_unity_providers(providers)
    return unity_cache.prepare(exe, outdir, game, env, unity_images, tell_step)


def build_ios_64(args, gamedir, outdir, app_name, bundle_id, env, dev_dir, exe_path):
    from pe2mac import pe64
    from anticheat import AC

    print("Detected 64-bit Windows executable (PE32+ / w64).")
    d3d11 = d3d11_resources(args.d3d11_shaders, args.sdk)   # before the long part
    source_exe_path = exe_path
    exe_dir = os.path.dirname(source_exe_path)
    exe_base = os.path.basename(source_exe_path).lower()

    NATIVE = NATIVE64
    CEF = ("libcef.dll", "chrome_elf.dll")

    plan = None
    if args.providers64:
        plan = json.loads(args.providers64.read_text())
        if plan["steam"] == "bridge":
            raise SystemExit("The Mac Steam bridge is available only with --for desktop")
        checked = variants64.resolve_folder(gamedir, plan["name"], plan)
        # Preview may append diagnostics about optional libraries it omitted.
        if (plan["limits"][:len(checked["limits"])] != checked["limits"]
                or {**checked, "limits": plan["limits"]} != plan or plan["exe"] != os.path.relpath(exe_path, gamedir)
                or (plan["steam"] == "account") != (args.steam == "account")):
            raise SystemExit("64-bit file set changed after preview. Check the files and build again")
        files = {m["path"]: os.path.join(gamedir, m["path"]) for m in plan["modules"]}
        exe_base = plan["exe"]
    else:
        files = {}
        for f in sorted(os.listdir(exe_dir)):
            fp = os.path.join(exe_dir, f)
            if os.path.isfile(fp) and f.lower().endswith((".exe", ".dll")):
                files[f.lower()] = fp
        files[exe_base] = source_exe_path

        explicit, late = [], []
        dlls = [] if args.auto or list(args.dlls) == ["--auto"] else args.dlls
        for names, group in ((dlls, explicit), (args.late_dll, late)):
            for d in names:
                dp = find_exe(exe_dir, d) if os.path.exists(os.path.join(exe_dir, d)) else find_exe(gamedir, d)
                dn = os.path.basename(dp).lower()
                if dn in STEAM64:
                    raise SystemExit(f"{d} is not translated: w64/steam_none.c answers for Steam on iOS. Leave it out of the list")
                files[dn] = dp
                group.append(dn)
        for path in args.runtime_dll:       # the game's own copy wins, as in Windows
            files.setdefault(os.path.basename(path).lower(), os.path.realpath(path))
    embedded = unity_for_mac(exe_path, outdir, args.sdk, plan, env)
    if embedded:
        print("Unity AOT: the native Mono bridge takes precedence over Windows Mono. "
              "Keeping the guest module layout for translation reuse.", flush=True)
    original_files = dict(files)
    skip = set(STEAM64)
    skip |= {f for f in files if AC.search(f)}

    protected = []
    for name, path in files.items():
        info = steamstub.inspect(path)
        if info and info.get("protected"):
            if not info.get("supported"):
                raise SystemExit(f"{os.path.basename(path)} is protected with SteamStub: "
                                 f"{info.get('reason', 'this version is not supported')}")
            if not info.get("app_id"):
                raise SystemExit(f"{os.path.basename(path)} is protected with SteamStub but has no AppID")
            protected.append((name, path, info))
    stub_appid = 0
    if protected:
        app_ids = sorted({info["app_id"] for _, _, info in protected})
        if len(app_ids) > 1:
            raise SystemExit("SteamStub modules use different AppIDs: " + ", ".join(map(str, app_ids)))
        stub_appid = app_ids[0]
        if args.steam != "account":
            names = ", ".join(sorted(os.path.basename(path) for _, path, _ in protected))
            verb = "is" if len(protected) == 1 else "are"
            raise SystemExit(f"{names} {verb} protected with SteamStub x64; use --steam account so Steam verifies "
                             "ownership before Transplant unpacks working copies")
        if args.steam_appid and args.steam_appid != stub_appid:
            raise SystemExit(f"--steam-appid {args.steam_appid} does not match the SteamStub AppID {stub_appid}")

    steam_appid, helper_dir = 0, os.path.join(outdir, "helper")
    if args.steam == "account":
        steam_appid = args.steam_appid or stub_appid or detect_steam_appid(gamedir)
        if not steam_appid:
            raise SystemExit("--steam account: no Steam AppID found for this game. Add --steam-appid")
        steam_tables()
        print(f"Steam: Transplant's Steam support, with ownership checked on this Mac (AppID {steam_appid})", flush=True)
        if protected:
            verified = False

            def verify_owner(app_id):
                nonlocal verified
                if not verified:
                    confirm_owner(app_id, helper_dir, gamedir)
                    verified = True
                return True

            try:
                unpacked, _ = steamstub.prepare_paths([path for _, path, _ in protected], outdir, steam_appid, verify_owner)
            except steamstub.SteamStubError as error:
                raise SystemExit(str(error))
            for name, path, _ in protected:
                files[name] = unpacked[str(Path(path).resolve())]
        else:
            confirm_owner(steam_appid, helper_dir, gamedir)
    elif plan and plan["steam"] != "none":
        steam_files = [p for p in files if Path(p).name.lower() in STEAM64]
        print("Steam: no host implementation. Guest files: " + (", ".join(steam_files) or "none"), flush=True)
    else:
        print("Steam: No Steam. Transplant answers without an account", flush=True)

    order, seen, cef_out = [], set(), []

    def uses_cef(f):
        try:
            return any(d in CEF for d, _ in pe64.PE64(files[f]).imports())
        except Exception:
            return False

    def visit(f):
        if f in seen or f not in files:
            return
        seen.add(f)
        if f in CEF or (f != exe_base and uses_cef(f)):
            skip.add(f)
            cef_out.append(os.path.basename(files[f]))
            print(f"not built (CEF/JIT): {f}", flush=True)
            return
        try:
            p = pe64.PE64(files[f])
            if not p.is64:
                return
        except Exception:
            return
        for d in sorted({d for d, _ in p.imports()}):
            if d in files and d not in skip and not d.startswith(NATIVE):
                visit(d)
        order.append(f)

    if plan:
        order = list(files)
    else:
        # Resolve all paths up front, but retain the existing DLL order and
        # addresses when a manifest adds modules loaded at runtime.
        for dn in [*explicit, exe_base, *late]:
            if dn != exe_base and dn in skip:
                raise SystemExit(f"{dn} is not translated. Leave it out of the list")
            visit(dn)

    order = [f for f in order if f != exe_base] + [exe_base]
    print("64-bit modules:", " ".join(order))
    left = unbuilt64(gamedir, {os.path.basename(f).lower() for f in order})
    if left:
        warn(f"not translated, so the program cannot load them: {', '.join(left)}")

    src_dir = os.path.join(outdir, "src64")
    # A normal build can change the module list, objects and CPU headers.
    # Let rebuild_ios record the new layout on the next runtime-only build.
    (Path(outdir) / "guest64.json").unlink(missing_ok=True)
    if plan:
        for m in plan["modules"]:
            print(f"Guest ({m['reason']}): {m['path']}", flush=True)
        print("Host:", ", ".join(plan["host"]), flush=True)
        print("Absent:", ", ".join(plan["absent"]), flush=True)
        # Custom builds have their own project. Clear stale module/part counts when the set shrinks.
        for pattern in ("src64/m[0-9]*.s", "obj64_*/lift_[0-9]*.o"):
            for old in Path(outdir).glob(pattern):
                old.unlink()
    thk_dir = os.path.join(outdir, "w64_thk")
    os.makedirs(src_dir, exist_ok=True)
    os.makedirs(thk_dir, exist_ok=True)

    # The program itself moves too, when it can: its usual 0x140000000 is where a big app's own image lies.
    parsed = [pe64.PE64(files[f]) for f in order]
    moves = [f != exe_base or p.base < 0x100000000 or p.dirs[5][1] > 0 for f, p in zip(order, parsed)]
    sdk_modes = ["iphoneos", "iphonesimulator"] if args.sdk == "both" else [args.sdk]
    # Modules lift independently: in parallel, capped by memory (a big DLL's lift takes gigabytes). The addresses are
    # in the code, so two SDKs with different ones need two lifts.
    # Both the address and the number are in the code, so a game keeps them for each module, whatever order they come in.
    places64 = module_places.Record(None if args.base64 else args.places)
    names64 = module_places.names_of(order)
    regs = [f"m{n}" for n in places64.number(names64)]
    moving = [n for n, m in zip(names64, moves) if m]

    def lift(place, d=src_dir, targets=" and ".join(sdk_modes)):
        os.makedirs(d, exist_ok=True)
        jobs = [(files[f], pfx, b, d) for f, pfx, b in zip(order, regs, place)]
        lifted_cs, asm_files, said = [], [], []
        started = time.monotonic()
        sizes, workers = [os.path.getsize(job[0]) for job in jobs], build_jobs.start("translate", len(jobs), targets)
        tell_modules(sizes, 0, workers)
        with ProcessPoolExecutor(max_workers=workers) as ex:
            for n, (pfx, msg, cs, asm_path) in enumerate(ex.map(_lift64, jobs), 1):
                tell_modules(sizes, n, workers)
                print(msg, flush=True)
                said.append(msg)
                lifted_cs += cs
                asm_files.append(asm_path)
        buildcache.stats.elapsed("translate", started)
        return lifted_cs, asm_files, d, said

    layouts, lifted = {}, {}
    shared = "iphoneos" if args.sdk == "both" else args.sdk
    if shared in ("iphoneos", "maccatalyst") and not args.base64:
        def once(place):
            lifted.clear()                  # they share a folder, so the last one is there
            lifted[place] = lift(place)
            return lifted[place][0]

        ready = [smaller_regions(files[f], src_dir)[0] for f in order] if buildcache.root() else []

        def kept64(path, pfx, b):
            return buildcache.has("lift64", lift_cache.translation_key(64, path, pfx, b)) if ready else False

        def missing(cs):
            sdk = shared, xcode_env(shared)[1]
            jobs = [(c, sdk, args.min_ios, dev_dir) for c in cs]
            with ProcessPoolExecutor(max_workers=_checkers(len(jobs))) as ex:
                return sum(told_each("saved", ex.map(_missing_part64, jobs, chunksize=4), len(jobs)))

        layouts[shared], why = layout64(shared, ready or order, regs, moves, [p.size for p, m in zip(parsed, moves) if m], kept64,
                                       *((once, missing) if args.sdk != "both" else ()), bases=settled64(places64, moving))
        print(f"Addresses of the modules: {why}", flush=True)
        keep64(places64, moving, [p.size for p, m in zip(parsed, moves) if m], [b for b in layouts[shared] if b is not None])
    for sdk_name in sdk_modes:
        if sdk_name in layouts:
            continue
        at = iter(bases64([p.size for p, m in zip(parsed, moves) if m], sdk_name, int(args.base64, 0) if args.base64 else None))
        layouts[sdk_name] = tuple(next(at) if m else None for m in moves)

    for n, place in enumerate(dict.fromkeys(layouts.values())):
        if place not in lifted:
            lifted[place] = lift(place, src_dir if not n else os.path.join(src_dir, f"at{n}"),
                                 " and ".join(sdk for sdk, at in layouts.items() if at == place))
        for msg in lifted[place][3]:
            buildcache.stats.module(msg)
    for old in Path(src_dir).glob("m[0-9]*.s"):          # of a module that this build does not have
        if old.stem not in regs:
            old.unlink()

    mods_c = os.path.join(src_dir, "mods.c")
    with open(mods_c, "w") as f:
        f.write(mods_source(regs, [x for x in cef_out if x.lower() not in CEF]))

    mark_a = os.path.join(src_dir, "mark_a.c")
    mark_z = os.path.join(src_dir, "mark_z.c")
    with open(mark_a, "w") as f:
        f.write('__attribute__((used, aligned(16))) void a64lift_begin(void) { __asm__ volatile("nop"); }\n')
    with open(mark_z, "w") as f:
        f.write('__attribute__((used, aligned(16))) void a64lift_end(void) { __asm__ volatile("nop"); }\n')

    sub_rel = os.path.relpath(exe_dir, gamedir)
    sub_rel = "" if sub_rel == "." else sub_rel.replace(os.sep, "/")
    cfg_c = os.path.join(src_dir, "ios_app64_config.c")
    with open(cfg_c, "w") as f:
        f.write(f'const char *daisy64_ios_app_name = {c_str(app_name)};\n')
        f.write(f'const char *daisy64_ios_sub = {c_str(sub_rel)};\n')
        f.write(f'const char *daisy64_ios_args = {c_str(args.args)};\n')
        f.write(f"int w64_offline = {1 if args.offline else 0};\n")
        f.write(f"const unsigned pe2_ios_steam_appid = {steam_appid};\n")
        if plan:
            f.write(provider_source(plan))

    # Generate iOS Arm64 thunks for all w64 runtime files (except a64glue.c, seh.s, steam64.m).
    _, ios_sdk_path = xcode_env("iphoneos")
    w64_dir = os.path.join(HERE, "w64")
    thk_jobs = []
    for f in sorted(os.listdir(w64_dir)):
        if not f.endswith((".c", ".m")) or f in W64_SKIP or f == "a64glue.c":
            continue
        stem, ext = os.path.splitext(f)
        thk_jobs.append((os.path.join(w64_dir, f), os.path.join(thk_dir, f"{stem}.a64{ext}"), ios_sdk_path, args.min_ios, dev_dir))

    if embedded:
        import unity_gen
        bridge = Path(outdir) / "unity64"
        report = unity_gen.gen_all(exe_path, str(bridge))
        print("Unity AOT bridge:", json.dumps(report), flush=True)
        for stem in ("mono_bridge", "mono_thunks"):
            thk_jobs.append((str(bridge / f"{stem}.c"), str(bridge / f"{stem}.a64.c"),
                             ios_sdk_path, args.min_ios, dev_dir))

    workers = max(1, min(len(thk_jobs), os.cpu_count() or 4))
    thk_outputs = []
    with ProcessPoolExecutor(max_workers=workers) as ex:
        for src, out, rc, so, se in ex.map(_gen_thunk64, thk_jobs):
            if rc:
                raise SystemExit(f"a64thunks failed on {src}:\n{so}\n{se}")
            thk_outputs.append(out)
    print(f"Generated iOS Arm64 thunks for {len(thk_outputs)} w64 runtime files.", flush=True)

    # Compile lifted guest code + image embeds into static archive(s) per selected SDK.
    sdk_guest_libs = {}
    for sdk_name in sdk_modes:
        lifted_cs, asm_files, lift_dir, _ = lifted[layouts[sdk_name]]
        s_env, s_path = xcode_env(sdk_name)
        target_triple, tool = triple(sdk_name, args.min_ios), ["xcrun", "--sdk", xcrun_sdk(sdk_name)]
        obj_dir = os.path.join(outdir, f"obj64_{sdk_name}")
        os.makedirs(obj_dir, exist_ok=True)
        c_inc = ["-I", HERE, "-I", w64_dir, "-I", os.path.join(HERE, "runtime", "arm64")]

        compile_jobs = []
        lifted_objs = []
        for idx, c in enumerate([mark_a] + lifted_cs + [mark_z]):
            obj = os.path.join(obj_dir, f"lift_{idx:05d}.o")
            compile_jobs.append((c, obj, sdk_name, s_path, target_triple, dev_dir, ["-O2", "-fno-strict-aliasing"] + c_inc))
            lifted_objs.append((c, obj))
        extra_objs = []
        for s in asm_files:
            obj = os.path.join(obj_dir, os.path.basename(s) + ".o")
            compile_jobs.append((s, obj, sdk_name, s_path, target_triple, dev_dir, ["-I", lift_dir]))
            extra_objs.append(obj)
        mods_o = os.path.join(obj_dir, "mods.o")
        compile_jobs.append((mods_c, mods_o, sdk_name, s_path, target_triple, dev_dir, ["-O1"] + c_inc))
        extra_objs.append(mods_o)

        started = time.monotonic()
        cworkers = build_jobs.start("compile", len(compile_jobs), sdk_name)
        print(f"Compiling {len(compile_jobs)} parts of the 64-bit guest code ({sdk_name})...", flush=True)
        with ProcessPoolExecutor(max_workers=cworkers) as ex:
            for src, rc, se, reused in ex.map(_compile_part64, compile_jobs):
                if reused is not None:
                    buildcache.stats.part(reused)
                if rc:
                    raise SystemExit(f"Compile failed ({sdk_name}) for {src}:\n{se[:3000]}")

        buildcache.stats.elapsed("compile", started)
        # Combine mark_a + lifted_objs + mark_z with `ld -r` so a64lift_begin..a64lift_end stay contiguous.
        lifted_combined = os.path.join(obj_dir, "lifted_all.o")
        subprocess.run(
            [*tool, "clang", "-target", target_triple, "-isysroot", s_path,
             "-r", "-nostdlib", "-o", lifted_combined] + fault_rows.link_inputs(obj_dir, lifted_objs, partial=True),
            check=True, env=s_env,
        )
        lib_name = f"lib{file_stem(app_name)}Guest64-{sdk_name}.a" if len(sdk_modes) > 1 else f"lib{file_stem(app_name)}Guest64.a"
        guest_lib = os.path.join(outdir, lib_name)
        if os.path.exists(guest_lib):
            os.remove(guest_lib)
        subprocess.run(
            [*tool, "libtool", "-static", "-o", guest_lib, lifted_combined] + extra_objs,
            check=True, env=s_env,
        )
        guest_archive.without_unwind(guest_lib)
        sdk_guest_libs[sdk_name] = guest_lib
        print(f"Archived 64-bit guest code ({sdk_name}): {guest_lib}", flush=True)

    write_info_plist(outdir, app_name, bundle_id, 0, args.display_name, args.build_number, args.app_version,
                     program=exe_path, controls=args.controls, starter=args.starter)

    code_paths = own_modules((original_files[f] for f in order), gamedir)
    resources = game_resources(args, gamedir, outdir, app_name, code_paths)
    resources += extra_resources(None, args.asset_catalog) + launcher_art(args.launcher_art, outdir)
    looks, named = mac_looks(args, outdir, app_name, exe_path)
    resources += looks
    resources += d3d11
    manifest = Path(outdir) / variants64.MANIFEST
    if plan:
        manifest.write_text(json.dumps(plan, indent=2))
        resources.append((str(manifest), False))
    else:
        manifest.unlink(missing_ok=True)
    if steam_appid:
        resources.append((os.path.join(helper_dir, "SteamProfile.plist"), False))

    rt_dir = os.path.join(HERE, "runtime")
    ios_dir = os.path.join(HERE, "ios")
    sources = [
        (cfg_c, ""),
        (os.path.join(w64_dir, "a64glue.c"), "-O2 -w"),
    ] + [(os.path.join(ios_dir, name), flags) for name, flags in HOST64]
    for p in thk_outputs:
        flags = "-fno-objc-arc -w" if p.endswith(".m") else "-w"
        sources.append((p, flags))

    maker, maker_flags = [], {}
    if args.device_shaders and names_dll([files[f] for f in order], rb"d3d12"):
        maker, maker_flags, words = shader_maker(outdir, sdk_modes)
        resources += words
        print("The app makes Direct3D 12 shaders it was not built with", flush=True)

    supported = " ".join(sdk_modes)
    sdkroot = "iphonesimulator" if args.sdk == "iphonesimulator" else "iphoneos"
    single_lib = None if len(sdk_guest_libs) > 1 else next(iter(sdk_guest_libs.values()))
    proj_dir = write_xcodeproj(
        outdir, app_name, bundle_id, args.min_ios, args.device_family, args.team_id,
        sources, resources, single_lib, rt_dir, ios_dir,
        extra_header_paths=[HERE, w64_dir],
        preproc_defs=["DAISY_EXTERNAL_W64_IMAGES=1"] + (["DAISY_PROVIDERS64=1"] if plan else []) + maker,
        other_ldflags=([] if len(sdk_guest_libs) > 1 else ["-force_load", f"$(SRCROOT)/{os.path.relpath(single_lib, outdir)}", *maker_flags.get(sdk_modes[0], [])]),
        sdk_flags=maker_flags,
        supported_platforms=supported,
        sdk_guest_libs=(sdk_guest_libs if len(sdk_guest_libs) > 1 else None),
        sdkroot=sdkroot, build_number=args.build_number, app_version=args.app_version,
        helpers=shader_converter(outdir, [files[f] for f in order], args.sdk),
        embedded=embedded,
        listens=args.sdk == "maccatalyst" and names_dll([files[f] for f in order], WINSOCK), build_settings=named,
    )
    print(f"Generated 64-bit Xcode project: {proj_dir}")
    if not args.build and not args.ipa:
        print(f"Next: open {proj_dir} in Xcode and choose a supported destination.")


def shader_maker(outdir, sdks):
    """What lets an app make Direct3D 12 shaders on the device (w64/d3d12_made.h, tools/dxil_kit.py).

    -> defines, {sdk: linker flags}, resources"""
    made = {sdk: dxil_kit.put(sdk, outdir) for sdk in sdks}
    return ["DAISY_MAKE12=1"], {sdk: [f"$(SRCROOT)/{lib.name}", "-lc++"] for sdk, (lib, _) in made.items()}, [(str(words), False) for _, words in list(made.values())[:1]]


def names_dll(files, dll):
    """One of the files imports this DLL or opens it by name."""
    for path in files:
        if os.path.getsize(path):
            with open(path, "rb") as f, mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ) as data:
                if re.search(dll + rb"\.dll", data, re.I):
                    return True
    return False


WINSOCK = rb"(?:ws2_32|wsock32)"


def shader_converter(outdir, files, sdk, kit=None):
    """[(file, folder in Contents)] that has a Mac app convert the Direct3D 12 shaders it meets (w64/d3d12_convert.h).

    Empty for iOS, which starts no other programs, and for a game that has no use for it."""
    if sdk != "maccatalyst":
        return []
    if not names_dll(files, rb"d3d12"):
        return []
    kit = Path(kit or places.part("kit/sc"))
    tool, lib = kit / "bin" / "conv12", kit / "lib" / "libmetalirconverter.dylib"
    if not tool.is_file() or not lib.is_file():
        warn("Apple's shader converter is missing, so what needs a Direct3D 12 shader that is not prepared will not be drawn. "
             "Download Transplant again. For a copy made from source, docs/RELEASE.md says how to add it")
        return []
    dest = Path(outdir) / "converter"
    shutil.rmtree(dest, ignore_errors=True)
    dest.mkdir(parents=True)
    out = [dest / "conv12", dest / lib.name, dest / "libdaisytarget.dylib"]
    older = kit / "bin" / "dxbc2dxil"           # for shaders in the bytecode of shader model 5
    if older.is_file():
        out.append(dest / older.name)
        shutil.copyfile(older, out[-1])
        out[-1].chmod(0o755)
    else:
        warn("Microsoft's dxbc2dxil is missing, so older shaders of a Direct3D 12 game will not be drawn. "
             "Download Transplant again. For a copy made from source, docs/RELEASE.md says how to add it")
    shutil.copyfile(tool, out[0])
    out[0].chmod(0o755)
    arch = subprocess.run(["lipo", "-archs", tool], check=True, capture_output=True, text=True).stdout.split()
    have = subprocess.run(["lipo", "-archs", lib], check=True, capture_output=True, text=True).stdout.split()
    if set(have) > set(arch):       # half of its 60 MB is for the other processor
        subprocess.run(["lipo", lib, *(x for a in arch for x in ("-extract", a)), "-output", out[1]], check=True)
    else:
        shutil.copyfile(lib, out[1])
    subprocess.run(["clang", *(x for a in arch for x in ("-arch", a)), "-mmacosx-version-min=13.0", "-dynamiclib", "-undefined", "dynamic_lookup",
                    "-install_name", "@rpath/" + out[2].name, "-o", out[2], Path(HERE) / "tools" / "msc12" / "target_os.c"], check=True)
    subprocess.run(["install_name_tool", "-add_rpath", "@executable_path/../Frameworks", out[0]], check=True, stderr=subprocess.DEVNULL)
    # What a sandboxed app starts is in that app's sandbox. Xcode signs these files again with the hardened runtime and
    # keeps the rights that they have. Without these two that runtime ignores DYLD_INSERT_LIBRARIES (run12) and, in an app
    # without a team, refuses the converter its own library.
    rights = dest / "conv12.entitlements"
    rights.write_bytes(plistlib.dumps({"com.apple.security.cs.disable-library-validation": True,
                                       "com.apple.security.cs.allow-dyld-environment-variables": True}))
    for path in out:
        subprocess.run(["codesign", "-s", "-", "-f", *(["--entitlements", rights] if path == out[0] else []), path], check=True, capture_output=True)
    print("Direct3D 12 shaders that are not prepared are converted while the game runs", flush=True)
    return [(str(p), "Frameworks" if p.suffix == ".dylib" else "Helpers") for p in out]


def uses_guest_api(steam_appid, regs):
    return not steam_appid and any(name.lower() == "steam_api.dll" for name, *_ in regs)


def steam_choice(choice, dlls, have):
    """The modules to translate for a --steam choice, and what answers the game's Steam calls.

    have: the game folder has a steam_api.dll. A listed copy is never dropped without a word."""
    listed = [d for d in dlls if d.lower() == "steam_api.dll"]
    rest = [d for d in dlls if d.lower() != "steam_api.dll"]
    if choice == "game":
        if not have:
            raise SystemExit("--steam game: this game folder has no steam_api.dll")
        # last, so the addresses of the other modules and their finished translations stay as they are
        return rest + (listed or ["steam_api.dll"])[:1], "the game's own steam_api.dll, as it is in the game folder"
    said = {"none": "No Steam. Transplant answers without an account",
            "account": "Transplant's Steam support, with ownership checked on this Mac"}[choice]
    return rest, said + (". The game's own steam_api.dll is not translated" if have else "")


def host32(guest_api):
    """(path, flags) of the runtime/ and ios/ files of a 32-bit app. tools/rebuild_ios.py brings an older project up to it.

    guest_api: the game's own steam_api.dll is translated. A native DLL takes precedence over a translated one in the
    loader, so the inactive bridge must not be registered over it."""
    rt_dir, ios_dir, sources = os.path.join(HERE, "runtime"), os.path.join(HERE, "ios"), []
    for f in sorted(os.listdir(rt_dir)):
        if not f.endswith((".c", ".m")) or f in RUNTIME_SKIP:
            continue
        flags = "-O2 -fno-objc-arc -w" if f in MRC_FILES else "-O2 -w"
        if f in ("d3d9_device.m", "d3d9_draw.m", "d3d9_shader.c", "d3d9_ff.c"):
            flags += " -DDAISY_IOS_D3D9"
        sources.append((os.path.join(rt_dir, f), flags))
    sources.append((os.path.join(rt_dir, "arm64", "glue.c"), "-O2 -w"))
    for f in sorted(os.listdir(ios_dir)):
        if not f.endswith((".c", ".m")) or f in IOS32_SKIP or (guest_api and f == "steam_ios.m"):
            continue
        flags = "-O2" if f in ("gdi_uikit.m", "game_import.m", "zip_stream.m", "zip_blocks.c", "PerfMonitor.m", "Mods.m", "ModPackage.m") else ""
        if guest_api and f == "AppHost.m":
            flags = "-DDAISY_GUEST_STEAM_API=1"
        sources.append((os.path.join(ios_dir, f), flags))
    return sources


def launcher_sources():
    """(path, flags) of what a launcher has a copy of its own of: the runtime and its window layer."""
    names = {os.path.join(HERE, "ios", f) for f in LAUNCHER_IOS}
    host = [(p, flags) for p, flags in host32(True) if os.path.basename(os.path.dirname(p)) != "ios" or p in names]
    return host + [(p, "-O2") for p in sorted(names - {p for p, _ in host})]


def _compile_launcher(job):
    cmd, dev_dir = job
    r = subprocess.run(cmd, capture_output=True, text=True, env=_ios_env(dev_dir))
    return cmd[-3], r.returncode, r.stderr


def launcher_library(ldir, guest_lib, sdk, min_ios, dev_dir, again=True):
    """Link the launcher's translated code with a runtime of its own (ios/GuestHost.h). Returns the library.

    It must not need anything of the app: in LiveContainer the app is a library itself, and dyld would not find it.
    again=False: the one that is there will do, if nothing it is made of has changed."""
    objs, jobs = os.path.join(ldir, "runtime"), []
    lib, note = os.path.join(ldir, LAUNCHER_LIB), os.path.join(ldir, "runtime.json")
    parts = sorted(p for d in ("runtime", "runtime/arm64", "ios") for p in glob.glob(os.path.join(HERE, d, "*")) if os.path.isfile(p)) + [
        os.path.join(ldir, "ios_manifest.c"), guest_lib]
    mark = hashlib.sha256(repr(buildcache.LINK_GUEST).encode())
    for p in parts:
        with open(p, "rb") as f:
            mark.update(hashlib.file_digest(f, "sha256").digest())
    if not again and os.path.exists(lib) and os.path.exists(note) and open(note).read() == mark.hexdigest():
        return lib
    shutil.rmtree(objs, ignore_errors=True)
    os.makedirs(objs)
    manifest = os.path.join(ldir, "ios_manifest.c")
    cc = _ios_cc(sdk, min_ios) + ["-g", *(f"-D{d}" for d in HOST_DEFINES + ["PE2_IOS_GDI=1", "DAISY_EXTERNAL_GUEST_WINDOW=1"]),
                                  *(f"-D{c}=Launcher{c}" for c in LAUNCHER_CLASSES), "-fvisibility=hidden",
                                  "-include", os.path.join(HERE, "ios", "LauncherBundle.h"),
                                  *(f"-I{os.path.join(HERE, d)}" for d in ("runtime/arm64", "runtime", "ios"))]
    if sdk[0] == "maccatalyst":     # UIKit for Mac is beside the Mac's own frameworks
        cc += ["-iframework", os.path.join(sdk[1], "System/iOSSupport/System/Library/Frameworks")]
    for src, flags in [(manifest, "")] + launcher_sources():
        arc = ["-fobjc-arc"] if src.endswith(".m") and "-fno-objc-arc" not in flags else []
        obj = os.path.join(objs, os.path.basename(src) + ".o")
        jobs.append((cc + arc + flags.split() + ["-fmodules", "-c", src, "-o", obj], dev_dir))
    print(f"Compiling the launcher's runtime ({len(jobs)} files)…", flush=True)
    with ProcessPoolExecutor(max_workers=max(1, min(len(jobs), os.cpu_count() or 4))) as ex:
        bad = [f"{src}\n{err[:3000]}" for src, rc, err in ex.map(_compile_launcher, jobs) if rc]
    if bad:
        raise SystemExit("The launcher's runtime did not compile:\n" + "\n".join(bad[:3]))
    r = subprocess.run(_ios_cc(sdk, min_ios) + [
        "-dynamiclib", "-o", lib, "-install_name", f"@rpath/{LAUNCHER_LIB}", "-Wl,-exported_symbol,_daisy_launcher_guest", "-Wl,-headerpad,0x1000",
        *buildcache.LINK_GUEST, "-Wl,-U,_pe2_layer_trace", "-Wl,-U,_pe2_present_surface", *[j[0][-1] for j in jobs], guest_lib, "-lz",
        *(["-iframework", os.path.join(sdk[1], "System/iOSSupport/System/Library/Frameworks")] if sdk[0] == "maccatalyst" else []),
        *[x for f in IOS_FRAMEWORKS for x in ("-framework", f)]], capture_output=True, text=True, env=_ios_env(dev_dir))
    if r.returncode:
        raise SystemExit("The launcher did not link:\n" + r.stderr[-6000:])
    subprocess.run(["xcrun", "dsymutil", lib, "-o", lib + ".dSYM"], check=True, capture_output=True, env=_ios_env(dev_dir))
    with open(note, "w") as f:
        f.write(mark.hexdigest())
    print(f"Linked the launcher: {lib}", flush=True)
    return lib


def launcher_problem(path):
    """Why a program cannot be a launcher here, or ''."""
    from pe2mac.rewrite import PE, clr_native_entry
    if is_pe64(path):
        return "a 64-bit program. Only a 32-bit launcher is supported"
    pe = PE(path)
    if len(pe.dirs) > 14 and pe.dirs[14][0] and clr_native_entry(pe) is None:
        return "a .NET program, which cannot be translated"
    return ""


def check_launcher(gamedir, exe_path, name):
    """The path of --launcher, once it is a program that can run before the game."""
    path = find_exe(gamedir, name)
    if os.path.samefile(path, exe_path):
        raise SystemExit("--launcher and the program are the same file")
    problem = launcher_problem(path)
    if problem:
        raise SystemExit(f"The launcher {name} is {problem}. Without it, the game starts directly")
    return path


def extra_resources(shader_library, asset_catalog):
    """Xcode must copy shaders.metallib verbatim and compile an optional asset catalog."""
    resources = []
    if shader_library:
        lib = Path(shader_library).absolute()
        if lib.name != "shaders.metallib" or not lib.is_file():
            raise SystemExit("--shader-library requires a file named shaders.metallib")
        with lib.open("rb") as f:
            if f.read(4) != b"MTLB":
                raise SystemExit("--shader-library is not a Metal library")
        resources.append((str(lib), False))
    if asset_catalog:
        catalog = Path(asset_catalog).absolute()
        if catalog.suffix != ".xcassets" or not (catalog / "Contents.json").is_file():
            raise SystemExit("--asset-catalog requires an .xcassets directory with Contents.json")
        resources.append((str(catalog), False))
    return resources


def shown_name(text):
    """The name of a Mac app's file, which the Dock and Finder show: the game's title without what a file name or an Xcode setting
    cannot have."""
    return re.sub(r"\s+", " ", re.sub(r'[/:]', "-", re.sub(r'["\\$\x00-\x1f\x7f]', "", text))).strip(" .") or "Game"


def mac_app(outdir):
    """The file name of the app that this project makes for a Mac, or None if it is the project's own."""
    for project in Path(outdir).glob("*.xcodeproj/project.pbxproj"):
        if m := re.search(r'^\s*WRAPPER_NAME = "?([^"\n]+?)"?;$', project.read_text(encoding="utf-8"), re.M):
            return m[1]
    return None


def mac_looks(args, outdir, app_name, exe_path):
    """What a Mac app shows as its name, and its icon -> (resources, build settings). Its own name stays: the folder of the
    saves, the program and the bundle ID go by it. So the name that is shown is in the words of a language, and in that of the file."""
    if args.sdk != "maccatalyst":
        return [], {}
    out, title = Path(outdir), args.display_name or app_name
    words = out / "en.lproj"
    words.mkdir(exist_ok=True)
    with open(words / "InfoPlist.strings", "wb") as f:
        plistlib.dump({"CFBundleName": title, "CFBundleDisplayName": title}, f)
    resources, icon = [(str(words), True)], out / "AppIcon.icns"
    icon.unlink(missing_ok=True)
    if not args.asset_catalog:
        import exeicon
        tries = [(exeicon.main, p) for p in (exe_path, args.launcher) if p] + [(exeicon.from_picture, args.launcher_art)] * bool(args.launcher_art)
        for make, source in tries:
            try:
                make(str(source), str(icon))
            except (SystemExit, OSError, ValueError, IndexError, StopIteration, struct.error):
                continue            # no icon in this one, or none that can be read
            if icon.is_file():
                print(f"Icon of the Mac app: from {os.path.basename(source)}", flush=True)
                break
    if icon.is_file():
        resources.append((str(icon), False))
        info = plistlib.loads((out / "Info.plist").read_bytes()) | {"CFBundleIconFile": icon.name}
        (out / "Info.plist").write_bytes(plistlib.dumps(info))
    return resources, {"WRAPPER_NAME": shown_name(title) + ".app"}


def launcher_art(image, outdir):
    """The cover the launcher shows, under the name ios/Launcher.m looks for. A local image: covers stay out of Git."""
    if not image:
        return []
    kind = Path(image).suffix.lower()
    if kind not in (".jpg", ".jpeg", ".png", ".heic") or not Path(image).is_file():
        raise SystemExit("--launcher-art requires a jpg, png or heic image")
    dest = Path(outdir) / ("LauncherArt" + {".jpeg": ".jpg"}.get(kind, kind))
    shutil.copyfile(image, dest)
    return [(str(dest), False)]


def d3d11_resources(folder, sdk):
    """shaders.metallib and shaders.json from tools/build_dx11lib.py, and sc/ from tools/convert_learned_stages.py.
    Optional: the app makes one that is missing here itself (w64/dxbc.c), which can show as a hitch. Only geometry and
    tessellation stages have to be here, because they are merged with the others before the build."""
    if not folder:
        return []
    root = Path(folder).absolute()
    out = []
    lib, names, stages = root / "shaders.metallib", root / "shaders.json", root / "sc"
    if lib.is_file() != names.is_file():
        raise SystemExit("--d3d11-shaders needs both shaders.metallib and shaders.json")
    if lib.is_file():
        with lib.open("rb") as f:
            head = f.read(12)
        want = {"iphoneos": 0x82, "iphonesimulator": 0x87, "maccatalyst": 0x86}[sdk]
        if head[:4] != b"MTLB" or head[11] not in (want, 0x82 if sdk == "maccatalyst" else want):       # as with the stages below
            raise SystemExit(f"{lib} was not built for {sdk} (tools/build_dx11lib.py --sdk {sdk})")
        out += [(str(lib), False), (str(names), False)]
    if stages.is_dir():
        kinds = {"iphonesimulator": b"-simulator", "maccatalyst": b"-macabi"}
        if sdk == "maccatalyst":        # Catalyst loads iOS libraries, which is what the converter makes for it
            kinds.pop(sdk)
        for f in sorted(stages.glob("*.metallib")):
            b = f.read_bytes()
            if b"air64-apple-ios" not in b or any((mark in b) != (kind == sdk) for kind, mark in kinds.items()):
                raise SystemExit(f"{f} was not built for {sdk} (tools/convert_learned_stages.py --sdk {sdk})")
        if (stages / "dx12.own").is_file():
            with (stages / "dx12.own").open("rb") as f:
                head = f.read(16)
            if head[:8] != b"D12OWN1\0" or int.from_bytes(head[12:16], "little") != (3 if sdk == "iphonesimulator" else 1):
                raise SystemExit(f"{stages / 'dx12.own'} was not built for {sdk} (tools/dx12_library.py --sdk {sdk})")
        out.append((str(stages), True))
    if not out:
        raise SystemExit(f"No Direct3D 11 shaders in {root}")
    return out


def own_modules(files, gamedir):
    """Where those of the translated files that are the game's lie in its folder. A Microsoft library that Transplant adds comes
    from elsewhere: it is in the app, and the game's folder and zip never have it."""
    paths = (os.path.relpath(f, gamedir).replace(os.sep, "/") for f in files)
    return [p for p in paths if not p.startswith("../")]


def game_resources(args, gamedir, outdir, app_name, code):
    """The game folder itself, or with --external-data only the list of files the app asks for on first launch.

    Call it after module discovery, which can add redistributable DLLs to gamedir."""
    if not args.external_data:
        return [(os.path.join(outdir, "data"), True)]
    manifest = os.path.join(outdir, game_data.MANIFEST)
    count, size = game_data.write_manifest(gamedir, manifest, args.display_name or app_name,
                                           [c.replace(os.sep, "/") for c in code])
    print(f"Game files stay out of the app: {count} files, {size} bytes listed in {manifest}", flush=True)
    if args.game_zip and not args.game_zip.exists():   # --sdk both comes here twice for PE32
        sums = {f["path"]: f["sha256"] for f in plistlib.loads(Path(manifest).read_bytes())["files"]}
        game_data.write_zip(gamedir, args.game_zip, not args.plain_zip, tell_step, args.last_game_zip, sums)
        print(f"Game zip for the app's first launch: {args.game_zip}", flush=True)
    return [(manifest, False)]


def runtime_folder(outdir, added, regs):
    """The libraries of Microsoft's that the game lacks, in a folder of the app: the runtime reads them there (runtime/loader.c)."""
    folder, used = os.path.join(outdir, RUNTIME), {r[3] for r in regs}
    shutil.rmtree(folder, ignore_errors=True)
    added = [a for a in added if "/" + os.path.basename(a) in used]
    if not added:
        return []
    os.makedirs(folder)
    for a in added:
        shutil.copyfile(a, os.path.join(folder, os.path.basename(a)))
    print("Added to the app:", " ".join(map(os.path.basename, added)), flush=True)
    return [(folder, True)]


def video_folder(outdir, videos):
    """Copies of the game's videos that the system can play, in a folder of the app (tools/movies.py, ios/WmvReader.m)."""
    folder = os.path.join(outdir, VIDEOS)
    shutil.rmtree(folder, ignore_errors=True)
    if not videos:
        return []
    os.makedirs(folder)
    for v in videos:
        to = os.path.join(folder, os.path.basename(v))
        try:
            os.link(v, to)
        except OSError:
            shutil.copyfile(v, to)
    size = sum(os.path.getsize(v) for v in videos)
    print(f"Added to the app: copies of {len(videos)} videos, {size / 1e6:.0f} MB", flush=True)
    return [(folder, True)]


def link_data(outdir, gamedir):
    link = Path(outdir) / "data"
    if link.is_symlink():
        if link.resolve() != Path(gamedir).resolve():
            raise SystemExit("Output belongs to another game. Use a fresh output directory")
    elif link.exists():
        raise SystemExit(f"Refusing to bundle an existing directory or file at {link}")
    else:
        link.symlink_to(gamedir, target_is_directory=True)


def main():
    p = argparse.ArgumentParser(description=__doc__, fromfile_prefix_chars="@",
                                epilog="Reuse a trusted @options-file with one argument per line.")
    p.add_argument("gamedir", help="Directory containing the Windows program (32-bit or 64-bit) and its assets")
    p.add_argument("outdir", help="Output build directory for lifted objects and generated .xcodeproj")
    p.add_argument("exe", help="Main Windows executable filename inside gamedir")
    p.add_argument("dlls", nargs="*", help="Additional DLLs to lift, or --auto to discover automatically")
    p.add_argument("--touch-menu-escape", action="store_true", help="Send Escape for the virtual Menu button (PE32)")
    p.add_argument("--touch-input", choices=["xinput", "dinput", "keyboard"], default="xinput",
                   help="Touch pad output. PE32 also supports a DirectInput gamepad or WASD and mouse buttons")
    p.add_argument("--controls", choices=CONTROLS, default="",
                   help="The on-screen controls the game starts with until the player chooses: a trackpad, one with movement keys, or a gamepad with a few keys. "
                        "Default: the player's Global profile, or what Transplant knows of the game")
    p.add_argument("--tap-pointer", type=float, default=0, metavar="N",
                   help="PE32: a tap moves a pointer that the game draws itself. N is how much mouse movement takes it one pixel further")
    p.add_argument("--d3d8to9", metavar="DLL", help="Stage a supplied D3D8-to-9 bridge in the game copy (PE32 --auto)")
    p.add_argument("--providers64", type=Path, help="Resolved 64-bit file set from port_setup.py")
    p.add_argument("--auto", action="store_true", help="Automatically discover dependent DLLs")
    p.add_argument("--late-dll", action="append", default=[], metavar="DLL",
                   help="PE32+: include this DLL after the program's imports. Repeat for each runtime module")
    p.add_argument("--launcher", metavar="EXE",
                   help="PE32: a program of the game folder that runs first and starts the main one (docs/IOS.md, Launchers)")
    p.add_argument("--launcher-dll", action="append", default=[], metavar="DLL", help="A DLL to lift for --launcher. Repeat it for each")
    p.add_argument("--launcher-auto", action="store_true", help="Automatically discover the DLLs that --launcher imports or names")
    p.add_argument("--runtime-dll", action="append", default=[], metavar="PATH",
                   help="A DLL that the game lacks, such as msvcp90.dll. It goes in the app, not in the game's files. Repeat it for each")
    p.add_argument("--name", help="iOS app display / target name (default: stem of exe)")
    p.add_argument("--bundle-id", help="iOS bundle identifier (default: local.daisy.<name>)")
    p.add_argument("--team-id", default="", help="Optional Apple Developer Team ID for automatic signing")
    p.add_argument("--steam-appid", type=int, default=None, help="Steam AppID (0 to disable; auto-detected if omitted)")
    p.add_argument("--steam", choices=["none", "account", "game"],
                   help="What answers the game's Steam calls. none: Transplant's stand-in. account: Transplant's "
                        "Steam support, after checking ownership with Steam on this Mac. game (PE32): the game's own "
                        "steam_api.dll, translated as it is (default for PE32: decided by --steam-appid and the module list)")
    p.add_argument("--provision-steam", action="store_true", help="Verify ownership on Mac Steam and embed SteamProfile.plist")
    p.add_argument("--prepare-wifi", action="store_true", help="Generate TLS-pinned WiFiPairing.plist for live LAN verification")
    shader = p.add_mutually_exclusive_group()
    shader.add_argument("--shader-recipes", help="Compile a PE32 D3D9 recipe directory for each selected SDK")
    shader.add_argument("--shader-library", help="iOS shaders.metallib built from D3D9 recipes (32-bit only)")
    p.add_argument("--no-prepared-shaders", action="store_true",
                   help="Build in no shaders, whatever other options name. The game makes each one as it runs, for a test")
    p.add_argument("--device-shaders", action="store_true",
                   help="64-bit Direct3D 12 games: the app makes the shaders it was not built with, on the device (docs/IOS.md). Experimental. "
                        "The first build with it fetches dxil-spirv and SPIRV-Cross from GitHub")
    p.add_argument("--d3d11-shaders", metavar="DIR",
                   help="64-bit only: shaders.metallib, shaders.json and sc/ made for this SDK (docs/IOS.md)")
    p.add_argument("--asset-catalog", help="Optional .xcassets folder containing AppIcon")
    p.add_argument("--launcher-art", metavar="IMAGE", help="Cover image for the launcher (jpg, png, heic); default: the app icon")
    p.add_argument("--external-data", action="store_true",
                   help="Leave the game files out of the app; it imports them once from a zip or folder")
    p.add_argument("--game-zip", type=Path, help="Also write the zip that an --external-data app imports")
    p.add_argument("--last-game-zip", type=Path, metavar="ZIP",
                   help="An older --game-zip of this game. Files that are the same in it are taken from there, not compressed again. It is only read")
    p.add_argument("--plain-zip", action="store_true",
                   help="Store large files in --game-zip as they are, not in compressed blocks. Quicker to write, and larger")
    p.add_argument("--movies-dir", help="Optional folder of pre-transcoded MP4 cutscenes to bundle")
    p.add_argument("--video", action="append", default=[], metavar="MP4",
                   help="PE32: a copy of one of the game's WMV videos that tools/movies.py made. Repeat it for each")
    p.add_argument("--min-ios", default="18.0", help="Minimum iOS / iPadOS deployment target (default: 18.0)")
    p.add_argument("--device-family", choices=["ipad", "universal"], default="ipad")
    p.add_argument("--sdk", choices=["iphoneos", "iphonesimulator", "maccatalyst", "both"], default="iphoneos",
                   help="Target SDK. PE32 both creates separate iphoneos/ and iphonesimulator/ projects. "
                        "maccatalyst makes the same app for a Mac")
    p.add_argument("--display-name", help="Home screen label, independent of the target name")
    p.add_argument("--app-version", default="1.0", help="User-facing app version, e.g. 1.2.3")
    p.add_argument("--build-number", type=int, default=1, help="Positive CFBundleVersion for matching crash reports")
    p.add_argument("--build", action="store_true", help="Build unsigned Release products for the chosen SDKs")
    p.add_argument("--ipa", type=Path, help="Build and verify an unsigned device IPA, checksum and symbols")
    p.add_argument("--places", type=Path, metavar="FILE", help="Where this game's modules are, kept between its builds so that their code is reused")
    p.add_argument("--base64", help="Base virtual address for 64-bit modules (default: near the top of the addresses an iPhone has)")
    p.add_argument("--args", default="", help="Command-line options the program starts with, separated by commas. With --launcher they follow the ones it gives")
    p.add_argument("--offline", action="store_true", help="Disable outbound network access for 64-bit programs")
    args = p.parse_args()
    try:
        build_jobs.check()
    except ValueError as e:
        p.error(str(e))

    gamedir = os.path.abspath(args.gamedir)
    outdir = os.path.abspath(args.outdir)
    buildcache.stats.output = outdir
    if Path(outdir).resolve().is_relative_to(Path(gamedir).resolve()):
        p.error("Keep generated files outside the game directory")
    if not re.fullmatch(r"[0-9]+(?:\.[0-9]+){0,2}", args.app_version):
        p.error("--app-version must have one to three numeric components")
    if args.build_number < 1:
        p.error("--build-number must be positive")
    if args.last_game_zip and not args.game_zip:
        p.error("--last-game-zip goes with --game-zip")
    if args.plain_zip and not args.game_zip:
        p.error("--plain-zip goes with --game-zip")
    if args.game_zip:
        if not args.external_data:
            p.error("--game-zip goes with --external-data")
        if args.game_zip.suffix.lower() != ".zip" or args.game_zip.resolve().is_relative_to(Path(gamedir).resolve()):
            p.error("Choose a new .zip outside the game directory")
        if os.path.lexists(args.game_zip):
            p.error("The game zip already exists. Leave out --game-zip to keep using it, or choose a new name")
    if args.ipa:
        if sys.version_info < (3, 11):
            p.error("--ipa requires Python 3.11 or newer")
        if args.sdk not in ("iphoneos", "both"):
            p.error("--ipa needs iphoneos or both")
        if args.ipa.resolve().is_relative_to(Path(gamedir).resolve()) or args.ipa.suffix != ".ipa":
            p.error("Choose a new .ipa outside the game directory")
        if any(os.path.lexists(str(args.ipa) + ext) for ext in ("", ".sha256", ".symbols")):
            p.error("Archive or sidecar already exists. Choose a new --ipa name")
    if args.no_prepared_shaders:
        args.shader_recipes = args.shader_library = args.d3d11_shaders = None
    if args.steam in ("none", "game"):
        if args.steam_appid or args.provision_steam or args.prepare_wifi:
            p.error(f"--steam {args.steam} does not use a Steam account. Leave out --steam-appid, --provision-steam and --prepare-wifi")
        args.steam_appid = 0
    elif args.steam == "account":
        if args.steam_appid == 0:
            p.error("--steam account needs the game's Steam AppID, not 0")
        args.provision_steam = not args.prepare_wifi
    if args.sdk == "both" and args.shader_library:
        p.error("Use --shader-recipes for both SDKs or supply one library per invocation")
    if args.sdk == "both" and args.d3d11_shaders:
        p.error("--d3d11-shaders holds one SDK's libraries. Build each SDK on its own")
    os.makedirs(outdir, exist_ok=True)
    app_name = check_name(args.name) if args.name is not None else (
        re.sub(r"[^A-Za-z0-9]", "", os.path.splitext(os.path.basename(args.exe))[0]) or "DaisyGame")
    bundle_id = check_bundle_id(args.bundle_id or f"local.daisy.{file_stem(app_name).replace('_', '-')}")

    modes = ["iphoneos", "iphonesimulator"] if args.sdk == "both" else [args.sdk]

    exe_path = find_exe(gamedir, args.exe)
    args.starter = [] if args.launcher else unreal_starter.options(gamedir, exe_path)       # a launcher gives the game its own
    if args.starter:
        print(f"The game's starter gives it these launch options: {' '.join(args.starter)}", flush=True)
    if args.late_dll and not is_pe64(exe_path):
        p.error("--late-dll requires a PE32+ program")
    if args.providers64 and (not is_pe64(exe_path) or args.d3d8to9 or args.dlls or args.auto or args.late_dll):
        p.error("--providers64 needs only the selected PE32+ program and its managed file set")
    if args.d3d8to9:
        if not args.auto or is_pe64(exe_path):
            p.error("--d3d8to9 requires a PE32 executable and --auto")
        daisy_build.stage_d3d8to9(gamedir, args.d3d8to9)
    if is_pe64(exe_path):
        if args.touch_input != "xinput" or args.touch_menu_escape:
            p.error("DirectInput and keyboard touch modes require a PE32 executable")
        if args.tap_pointer:
            p.error("--tap-pointer supports PE32 only")
        for path in args.runtime_dll:
            if not path.lower().endswith(".dll") or not os.path.isfile(path) or not is_pe64(path):
                p.error(f"--runtime-dll: {path} is not a 64-bit DLL")
            if args.providers64:
                p.error("--providers64 has the libraries of its file set")
        if args.launcher:
            p.error("--launcher supports PE32 only. This game's own program is 64-bit")
        if args.steam == "game":
            p.error("--steam game supports PE32 only. Use --steam account or none")
        if args.prepare_wifi:
            p.error("--prepare-wifi supports PE32 only. Use --steam account")
        link_data(outdir, gamedir)
        env, _ = xcode_env("iphoneos")
        dev_dir = env.get("DEVELOPER_DIR", "")
        if args.shader_library or args.shader_recipes:
            raise SystemExit("--shader-library and --shader-recipes currently support PE32 only")
        ignored = [flag for flag, used in (
            ("--provision-steam", args.provision_steam and args.steam != "account"),
            ("--steam-appid", bool(args.steam_appid) and args.steam != "account"), ("--movies-dir", bool(args.movies_dir)), ("--video", bool(args.video)),
        ) if used]
        if ignored:
            warn(f"{', '.join(ignored)} {'is' if len(ignored) == 1 else 'are'} not supported for 64-bit programs "
                 "yet and will be ignored.")
        build_ios_64(args, gamedir, outdir, app_name, bundle_id, env, dev_dir, exe_path)
        for target in modes:
            build_product(args, outdir, app_name, gamedir, target, env)
        return

    for path in args.video:
        if not os.path.isfile(path):
            p.error(f"--video: {path} is not there")
    for path in args.runtime_dll:
        if not os.path.isfile(path) or not path.lower().endswith(".dll") or is_pe64(path):
            p.error(f"--runtime-dll: {path} is not a 32-bit DLL")
    if args.launcher:
        args.launcher = check_launcher(gamedir, exe_path, args.launcher)
    elif args.launcher_dll or args.launcher_auto:
        p.error("--launcher-dll and --launcher-auto go with --launcher")
    for target in modes:
        dest = os.path.join(outdir, target) if args.sdk == "both" else outdir
        os.makedirs(dest, exist_ok=True)
        link_data(dest, gamedir)
        env, sdk_path = xcode_env(target)
        print(f"Using {target} SDK: {sdk_path}")
        build_ios_32(args, gamedir, dest, app_name, bundle_id, env, (target, sdk_path), exe_path)
        build_product(args, dest, app_name, gamedir, target, env)


def build_product(args, outdir, name, gamedir, target, env):
    package = args.ipa if target == "iphoneos" else None
    if args.build or package:
        run_xcode(outdir, name, gamedir, target, env, args.external_data, package)


def run_xcode(outdir, name, gamedir, target, env, external_data, package=None, quiet=False):
    project = Path(outdir) / (name + ".xcodeproj")
    derived = Path(outdir) / "Derived"
    platform = {"iphonesimulator": "generic/platform=iOS Simulator",
                "maccatalyst": "generic/platform=macOS,variant=Mac Catalyst"}.get(target, "generic/platform=iOS")
    # A Mac runs nothing unsigned, and the sandbox comes from the signature. "-" signs for this Mac only.
    sign = ["CODE_SIGN_STYLE=Manual", "CODE_SIGN_IDENTITY=-"] if target == "maccatalyst" else ["CODE_SIGNING_ALLOWED=NO"]
    sdk = [] if target == "maccatalyst" else ["-sdk", target]
    app = derived / "Build" / "Products" / ("Release-" + target) / (target == "maccatalyst" and mac_app(outdir) or name + ".app")
    if app.exists() and (app / "data").exists() == external_data:
        shutil.rmtree(app)   # an incremental build would keep the other mode's resources
    started = time.monotonic()
    subprocess.run(["xcodebuild", *(["-quiet"] if quiet else []), "-project", project, "-scheme", name, "-configuration", "Release",
                    *sdk, "-destination", platform, "-derivedDataPath", derived, "ARCHS=arm64", *sign, "build"],
                   check=True, env=env)
    buildcache.stats.elapsed("app", started)
    print(f"Built {app}", flush=True)
    symbols = Path(outdir) / "launcher" / (LAUNCHER_LIB + ".dSYM")
    if symbols.is_dir():
        shutil.copytree(symbols, app.parent / symbols.name, dirs_exist_ok=True)
    if package:
        subprocess.run([sys.executable, "-I", "-B", os.path.join(HERE, "tools", "package_ios.py"),
                        app, gamedir, package, "--symbols"], check=True, env=env)


def guest_modules(gamedir, outdir, exe_path, dlls, sdk, min_ios, dev_dir, near=None, added=(), places=None):
    """(jobs, regs) of one 32-bit program: it stays at its own address, and its DLLs go around it. added: paths of DLLs that
    are not the game's and go in the app. They come last, so the game's keep their addresses, and their place starts with "/".
    places: the file that remembers the addresses (tools/module_places.py)."""
    jobs, regs, base = [], [], 0x01000000
    exe_lo = exe_hi = 0
    added = [a for a in added if os.path.basename(a).lower() not in {d.lower() for d in dlls}]
    for idx, name in enumerate([os.path.basename(exe_path), *dlls, *map(os.path.basename, added)]):
        own = idx <= len(dlls)
        path = exe_path if idx == 0 else daisy_build.find(gamedir, name, near) if own else added[idx - len(dlls) - 1]
        b = open(path, "rb").read(4096)
        pe = struct.unpack_from("<I", b, 0x3c)[0]
        size = struct.unpack_from("<I", b, pe + 24 + 56)[0]
        if idx == 0:
            mb = struct.unpack_from("<I", b, pe + 24 + 28)[0]
            exe_lo, exe_hi = mb, mb + size
        else:
            if base < exe_hi and base + size > exe_lo:
                base = (exe_hi + 0xffff) & ~0xffff
            mb = base
            base = (base + size + 0xffff) & ~0xffff
        jobs.append((path, daisy_build.prefix(name), mb, os.path.join(outdir, daisy_build.prefix(name)), sdk, min_ios, dev_dir))
        regs.append((os.path.basename(path), daisy_build.prefix(name), size,
                     os.path.relpath(path, gamedir).replace(os.sep, "/") if own else "/" + os.path.basename(path)))
    names, sizes = module_places.names_of([j[0] for j in jobs[1:]]), [r[2] for r in regs[1:]]

    def first():
        if base > 0x1e800000:
            raise SystemExit("Modules exceed 32-bit guest address limit (0x1e800000).")
        return [j[2] for j in jobs[1:]]

    def rooms(size):
        return [(size + 0xffff) & ~0xffff]
    record = module_places.Record(places)
    system = "32:" + os.path.basename(exe_path).lower()             # a launcher has addresses of its own
    at = record.settle(system, names, sizes, first, rooms, 0x01000000, 0x1e800000, blocked=[(exe_lo, (exe_hi + 0xffff) & ~0xffff)])
    record.keep(system, names, sizes, at, rooms, 0x1e800000)
    return [jobs[0], *((*j[:2], a, *j[3:]) for j, a in zip(jobs[1:], at))], regs


def archive_guest(outdir, app_name, jobs, regs, optional, target, env):
    """Archive the translated modules of one program. Returns (jobs, regs, archive) without optional ones that failed."""
    bad = [j for j in jobs if not os.path.exists(j[3] + ".ios.o")]
    if any(j[1] not in optional for j in bad):
        raise SystemExit("Needed module failed to lift/compile: " + " ".join(os.path.basename(j[0]) for j in bad if j[1] not in optional))
    jobs = [j for j in jobs if j not in bad]
    bad_pfx = {j[1] for j in bad}
    regs = [r for r in regs if r[1] not in bad_pfx]
    guest_lib = os.path.join(outdir, f"lib{file_stem(app_name)}Guest.a")
    if os.path.exists(guest_lib):
        os.remove(guest_lib)
    subprocess.run(["xcrun", "--sdk", xcrun_sdk(target), "libtool", "-static", "-o", guest_lib] + [j[3] + ".ios.o" for j in jobs],
                   check=True, env=env)
    guest_archive.without_unwind(guest_lib)
    print(f"Archived guest code: {guest_lib}")
    return jobs, regs, guest_lib


def build_ios_32(args, gamedir, outdir, app_name, bundle_id, env, sdk, exe_path):
    dev_dir = env.get("DEVELOPER_DIR", "")
    target, _ = sdk
    ignored = [flag for flag, used in (
        ("--base64", bool(args.base64)), ("--offline", args.offline),
        ("--d3d11-shaders", bool(args.d3d11_shaders)),
    ) if used]
    if ignored:
        warn(f"{', '.join(ignored)} only apply to 64-bit programs and will be ignored.")

    exe_basename = os.path.basename(exe_path)
    near = os.path.dirname(exe_path) if args.launcher else None     # a launcher can have other copies of the same DLLs
    dlls = list(args.dlls)
    optional = set()
    if args.auto or dlls == ["--auto"]:
        vc = daisy_build.add_vc32(gamedir)
        need, opt = daisy_build.auto_modules(gamedir, exe_basename, near)
        need += [d for d in vc if d not in need and d not in opt]
        # Skip steam_api.dll lifting when handled by ios/steam_ios.m.
        dlls = [d for d in (need + opt) if d.lower() != "steam_api.dll"]
        optional = {daisy_build.prefix(d) for d in opt}
        print("modules:", " ".join(dlls) if dlls else "(exe only)")
    if args.steam:
        dlls, answers = steam_choice(args.steam, dlls, "steam_api.dll" in daisy_build.lib_index(gamedir, near))
        print(f"Steam: {answers}", flush=True)

    added = args.runtime_dll      # the game can do without one that cannot be translated, as it did before
    optional |= {daisy_build.prefix(os.path.basename(a)) for a in added} - {daisy_build.prefix(d) for d in dlls}
    jobs, regs = guest_modules(gamedir, outdir, exe_path, dlls, sdk, args.min_ios, dev_dir, near, added, args.places)
    ldir, ljobs, lregs, loptional = os.path.join(outdir, "launcher"), [], [], set()
    if args.launcher:
        os.makedirs(ldir, exist_ok=True)
        lnear, ldlls = os.path.dirname(args.launcher), list(args.launcher_dll)
        if args.launcher_auto:
            need, opt = daisy_build.auto_modules(gamedir, os.path.basename(args.launcher), lnear, beside=False)
            ldlls = [d for d in need + opt if d.lower() != "steam_api.dll" or args.steam == "game"]
            loptional = {daisy_build.prefix(d) for d in opt}
        print("launcher:", os.path.relpath(args.launcher, gamedir), "with", " ".join(ldlls) if ldlls else "no DLLs", flush=True)
        loptional |= {daisy_build.prefix(os.path.basename(a)) for a in added} - {daisy_build.prefix(d) for d in ldlls}
        ljobs, lregs = guest_modules(gamedir, ldir, args.launcher, ldlls, sdk, args.min_ios, dev_dir, lnear, added, args.places)
    elif os.path.isdir(ldir):       # of an earlier build with these files; the app starts what it finds
        shutil.rmtree(ldir)

    # Steam first: a missing licence should not wait for the translation
    steam_appid = args.steam_appid if args.steam_appid is not None else detect_steam_appid(gamedir)
    if args.steam == "account" and not steam_appid:
        raise SystemExit("--steam account: no Steam AppID found for this game. Add --steam-appid")
    helper_dir = os.path.join(outdir, "helper")
    if steam_appid:
        print(f"Steam AppID: {steam_appid}")
        have = [n for n in ("SteamProfile.plist", "WiFiPairing.plist") if os.path.isfile(os.path.join(helper_dir, n))]
        if not (args.provision_steam or args.prepare_wifi or have):
            warn(f"this is a Steam game (AppID {steam_appid}) and the build has no Steam profile: Steam calls will "
                 "fail, and a game that requires Steam will stop at launch with a message saying so. Add "
                 "--provision-steam (Steam signed in on this Mac) or --prepare-wifi, or --steam-appid 0 if the game "
                 "runs without Steam.")
        if args.provision_steam:
            confirm_owner(steam_appid, helper_dir, gamedir)
        if args.prepare_wifi:
            subprocess.run([sys.executable, "-I", "-B", "-u", os.path.join(HERE, "tools", "steam_ios_helper.py"),
                            "--app-id", str(steam_appid), "--out-dir", helper_dir, "--prepare-wifi"], check=True)

    (Path(outdir) / "guest32.json").unlink(missing_ok=True)
    lift_and_compile_all_32(jobs + ljobs)

    jobs, regs, guest_lib = archive_guest(outdir, app_name, jobs, regs, optional, target, env)
    movies_dir_name = os.path.basename(os.path.abspath(args.movies_dir)) if args.movies_dir else "Films"
    manifest_c = write_manifest(outdir, app_name, bundle_id, exe_basename, regs, jobs, steam_appid, movies_dir_name, args.args)
    write_info_plist(outdir, app_name, bundle_id, steam_appid, args.display_name, args.build_number, args.app_version,
                     touch_input=args.touch_input, menu_escape=args.touch_menu_escape,
                     catalyst=target == "maccatalyst", tap_pointer=args.tap_pointer, program=exe_basename, controls=args.controls,
                     starter=args.starter)

    embedded = []
    if args.launcher:
        ljobs, lregs, launcher_a = archive_guest(ldir, app_name, ljobs, lregs, loptional, target, env)
        write_manifest(ldir, app_name, bundle_id, os.path.basename(args.launcher), lregs, ljobs, 0, movies_dir_name)
        embedded.append(launcher_library(ldir, launcher_a, sdk, args.min_ios, dev_dir))

    resources = game_resources(args, gamedir, outdir, app_name, sorted({r[3] for r in regs + lregs if not r[3].startswith("/")}))
    resources += runtime_folder(outdir, added, regs + lregs) + video_folder(outdir, args.video)
    library = args.shader_library
    if args.shader_recipes:
        library = os.path.join(outdir, "shaders.metallib")
        subprocess.run([sys.executable, "-I", "-B", os.path.join(HERE, "tools", "ios_shaderlib.py"),
                        args.shader_recipes, library, "--sdk", "iphoneos" if target == "maccatalyst" else target,     # Catalyst loads those
                        "--min-ios", args.min_ios],
                       check=True, env=env)
    resources += extra_resources(library, args.asset_catalog) + launcher_art(args.launcher_art, outdir)
    looks, named = mac_looks(args, outdir, app_name, exe_path)
    resources += looks
    if args.movies_dir and os.path.isdir(args.movies_dir):
        movies_link = os.path.join(outdir, movies_dir_name)
        if os.path.islink(movies_link):
            os.unlink(movies_link)
        if not os.path.exists(movies_link):
            os.symlink(os.path.abspath(args.movies_dir), movies_link)
        resources.append((movies_link, True))

    for plist_name in ("SteamProfile.plist", "WiFiPairing.plist"):
        pfile = os.path.join(helper_dir, plist_name)
        if steam_appid and os.path.isfile(pfile):   # a profile left by an earlier build stays out of an app without Steam
            resources.append((pfile, False))

    rt_dir, ios_dir = os.path.join(HERE, "runtime"), os.path.join(HERE, "ios")
    sources = [(manifest_c, "")] + host32(uses_guest_api(steam_appid, regs))
    proj_dir = write_xcodeproj(
        outdir, app_name, bundle_id, args.min_ios, args.device_family, args.team_id,
        sources, resources, guest_lib, rt_dir, ios_dir,
        supported_platforms=target, sdkroot=target, build_number=args.build_number, app_version=args.app_version,
        embedded=embedded, listens=target == "maccatalyst" and names_dll([job[0] for job in jobs + ljobs], WINSOCK), build_settings=named,
    )
    print(f"Generated Xcode project: {proj_dir}")
    if not args.build and not args.ipa:
        print(f"Next: open {proj_dir} in Xcode and select a {target} destination.")


if __name__ == "__main__":
    ensure_capstone()
    with buildcache.session():
        main()
    buildcache.stats.report()
