#!/usr/bin/env python3
"""Experimental iOS build for a self-contained Apple silicon SDL2 game."""
import argparse
from contextlib import redirect_stdout
from pathlib import Path
import plistlib
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
import mac_game  # noqa: E402

FRAMEWORKS = """CoreVideo CoreAudio AudioToolbox AVFoundation CoreGraphics CoreMotion
Foundation GameController Metal OpenGLES QuartzCore UIKit CoreHaptics SystemConfiguration Security""".split()


def run(*cmd):
    subprocess.run(cmd, check=True)


def build(args):
    out = args.out.resolve()
    sdl = args.sdl.resolve()
    simulator = args.sdk == "iphonesimulator"
    target = "arm64-apple-ios18.0" + ("-simulator" if simulator else "")
    image = mac_game.Image(args.app)
    providers = mac_game.providers(args.host)
    imports = mac_game.redirects(args.redirect)
    if not (sdl / "libSDL2.a").is_file():
        raise SystemExit(f"Build SDL2 for {args.sdk} first")
    out.mkdir(parents=True)
    app = out / "Game.app"
    exe = app / "Game"
    dylib = app / "Frameworks" / "MacGame.dylib"
    dylib.parent.mkdir(parents=True)
    with (out / "conversion.log").open("w") as report, redirect_stdout(report):
        image.summary()
        dylib.write_bytes(mac_game.link(image, providers, simulator, mac_game.unbound(args.unbound), imports))
    print(f"Check host providers and unbound Mac imports in {out / 'conversion.log'}")
    dylib.chmod(0o755)
    run("xcrun", "dyld_info", "-validate_only", dylib)
    with (out / "game.nm").open("wb") as symbols:
        subprocess.run(["xcrun", "nm", "-n", image.path], stdout=symbols, check=True)
    info = dict(CFBundleIdentifier=args.bundle_id, CFBundleExecutable=exe.name, CFBundleDisplayName=args.name,
                CFBundleVersion=args.build_number, CFBundleShortVersionString=args.version,
                CFBundleName=exe.name, CFBundlePackageType="APPL", MinimumOSVersion="18.0",
                CFBundleSupportedPlatforms=["iPhoneSimulator" if simulator else "iPhoneOS"],
                UIDeviceFamily=[1, 2], UILaunchScreen={}, DAISYArguments=args.arg,
                UIApplicationSupportsIndirectInputEvents=True, UIRequiresFullScreen=True,
                UIStatusBarHidden=True, UIFileSharingEnabled=True, LSSupportsOpeningDocumentsInPlace=True,
                UISupportedInterfaceOrientations=["UIInterfaceOrientationLandscapeLeft",
                                                  "UIInterfaceOrientationLandscapeRight"])
    scene = dict(UISceneDelegateClassName="MacGameScene", UISceneConfigurationName="Game")
    info["UIApplicationSceneManifest"] = dict(UIApplicationSupportsMultipleScenes=False,
        UISceneConfigurations={"UIWindowSceneSessionRoleApplication": [scene]})
    if args.icon:
        for filename, size in (("Icon@2x.png", 120), ("Icon@3x.png", 180), ("Pad@2x.png", 152)):
            run("sips", "-s", "format", "png", "-z", str(size), str(size), args.icon, "--out", app / filename)
        for key, icon in (("CFBundleIcons", "Icon"), ("CFBundleIcons~ipad", "Pad")):
            info[key] = dict(CFBundlePrimaryIcon=dict(CFBundleIconFiles=[icon]))
    (app / "Info.plist").write_bytes(plistlib.dumps(info))
    cc = ["xcrun", "--sdk", args.sdk, "clang", "-target", target]
    obj = out / "Host.o"
    run(*cc, "-O2", "-g", "-fobjc-arc", "-Wall", "-Werror",
        "-I", sdl / "include-config-release/SDL2", "-I", sdl / "include/SDL2",
        "-c", ROOT / "macios/Host.m", "-o", obj)
    run(*cc, obj, "-Xlinker", "-force_load", "-Xlinker", sdl / "libSDL2.a",
        "-Wl,-export_dynamic", "-Wl,-no_adhoc_codesign", "-lc++", "-liconv",
        *(part for framework in FRAMEWORKS for part in ("-framework", framework)), "-o", exe)
    exports = {line.split()[-1] for line in mac_game.lines("dyld_info", "-exports", exe) if line.split()}
    missing = (set(providers.values()) | set(imports.values())) - exports
    if missing:
        raise SystemExit("Missing iOS host exports: " + ", ".join(sorted(missing)))
    run("xcrun", "dyld_info", "-platform", exe, dylib)
    run("xcrun", "dsymutil", exe, "-o", out / "Game.app.dSYM")
    if simulator:
        run("codesign", "-s", "-", dylib)
        run("codesign", "-s", "-", app)
        run("codesign", "--verify", "--strict", "--deep", app)
    elif args.ipa:
        # A stripped guest has no source lines. Keep the original symbol map
        # beside its UUID and binary for mapping image offsets in crash logs.
        run("xcrun", "dsymutil", dylib, "-o", out / "MacGame.dylib.dSYM")
        run(sys.executable, "-I", "-B", ROOT / "tools/package_ios.py", app, args.ipa, "--no-game", "--symbols")
        (Path(str(args.ipa) + ".symbols") / "game.nm").write_bytes((out / "game.nm").read_bytes())
    print(app)


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__, fromfile_prefix_chars="@")
    p.add_argument("app", type=Path)
    p.add_argument("out", type=Path, help="fresh output directory")
    p.add_argument("--host", type=Path, required=True, help="Mac symbol and optional host replacement per line")
    p.add_argument("--redirect", type=Path, help="Mac library, imported symbol and host export per line")
    p.add_argument("--sdk", choices=["iphoneos", "iphonesimulator"], required=True)
    p.add_argument("--sdl", type=Path, required=True, help="SDL2 CMake build for the selected SDK")
    p.add_argument("--unbound", type=Path, help="reviewed, unreachable Mac imports, one library and symbol per line")
    p.add_argument("--name", required=True)
    p.add_argument("--bundle-id", required=True)
    p.add_argument("--version", default="1.0")
    p.add_argument("--build-number", default="1")
    p.add_argument("--arg", action="append", default=[])
    p.add_argument("--icon", type=Path)
    p.add_argument("--ipa", type=Path)
    opts = p.parse_args()
    if opts.ipa and opts.sdk != "iphoneos":
        p.error("--ipa requires --sdk iphoneos")
    try:
        build(opts)
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        p.error(str(error))
