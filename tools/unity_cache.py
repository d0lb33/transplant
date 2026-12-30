"""Prepare Unity Mono images for a Catalyst project. The fork is shared by Unity
version. A set of AOT images depends on every assembly it was compiled against."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

import buildcache
import places
import unity

TOOLS = Path(__file__).resolve().parent
SCRIPT = TOOLS / "unity_aot.sh"
KIND = "unity-arm64"
RUNTIMES = ("libmono-2.0.dylib", "libmonoboehm-2.0.dylib", "libmonobdwgc-2.0.dylib", "libMonoPosixHelper.dylib")


def detect(exe):
    # Avoid reading the entire PE of unrelated games.
    exe = Path(exe)
    if not (exe.parent / "MonoBleedingEdge/EmbedRuntime").is_dir() or not exe.with_name(exe.stem + "_Data").is_dir():
        return None
    game = unity.detect(str(exe))
    if game.get("backend") != "mono" or game.get("flavour") != "bleedingedge" or game.get("bits") != 64:
        return None
    if game["route"] != "aot" or "arm64" not in game.get("arches", ()):
        raise SystemExit(f"Cannot build this Unity player for Apple silicon. {game['why']}")
    return game


def inputs(game):
    folder = Path(game["folder"]) / game["managed"]
    dlls = sorted(folder.glob("*.dll"))
    if not (folder / "mscorlib.dll").is_file():
        raise SystemExit(f"Missing Unity core library in {folder}. Check the game files.")
    if any(p.is_symlink() or not p.is_file() for p in dlls):
        raise SystemExit("Unity managed assemblies must be regular files.")
    return dlls


def image_key(game, dlls, branch, commit, env, compiler):
    patches = Path(env.get("UNITY_MONO_PATCHES") or TOOLS / "unity_patches")
    files = [SCRIPT, TOOLS / "unity.py", *sorted(patches.glob("*.patch")), *sorted((patches / branch).glob("*.patch"))]
    return buildcache.key(KIND, game["version"], branch, commit, compiler,
                          *(env.get(n, "") for n in ("UNITY_MINOS", "UNITY_MONO_GC_FLAGS", "UNITY_MONO_REPO")),
                          *((f.name, buildcache.file_hash(f)) for f in files + dlls))


def members(folder, dlls):
    # Only request known basenames, never paths supplied by a cache entry.
    manifest = folder / "manifest.txt"
    paths = {line[66:] for line in manifest.read_text().splitlines() if line[64:66] == "  "}
    items = {"manifest": manifest, "skipped": folder / "skipped.txt"}
    for name in RUNTIMES:
        if "runtime/" + name in paths:
            items[name] = folder / "runtime" / name
    for i, f in enumerate(dlls):
        items[str(i)] = folder / "managed" / (f.name + ".dylib")
    return items


def restore(folder, key, dlls):
    if not buildcache.get(KIND, key, {"manifest": folder / "manifest.txt"}):
        return False
    try:
        files = members(folder, dlls)
    except (OSError, UnicodeError):
        return False
    if not buildcache.get(KIND, key, files):
        return False
    for f in dlls:
        shutil.copyfile(f, folder / "managed" / f.name)
    return True


def compile_images(exe, cache, folder, branch, env, step, count):
    cmd = ["/bin/bash", str(SCRIPT), str(exe), str(cache), str(folder), "--arch", "arm64", "--branch", branch]
    # A Finder launch uses a system-only PATH. Autogen may need Homebrew's
    # autotools on a first build without pre-generated configure scripts.
    env = dict(env, PATH=env.get("PATH", os.defpath) + ":/opt/homebrew/bin:/usr/local/bin")
    done = 0
    with subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                          text=True, errors="replace", env=env) as child:
        for line in child.stdout:
            print(line, end="", flush=True)
            if line.startswith("unity_aot: Compiling "):
                step("unity", done, count)
                done += 1
        if child.wait():
            raise SystemExit(f"Unity ARM64 compilation failed. See the build log and {folder / 'logs'}")
    step("unity", count, count)


def prepare(exe, out, game, env, verify, step):
    dlls = inputs(game)
    branch = game["branches"][0]
    cache = places.cache("unity") / "mono"
    project = Path(out) / "unity64"
    project.mkdir(parents=True, exist_ok=True)
    step("mono", 0, 1)
    print(f"Unity {game['version']}: preparing {len(dlls)} assemblies for ARM64 with {branch}", flush=True)
    compiler = subprocess.check_output(["xcrun", "--sdk", "macosx", "clang", "--version"], env=env, text=True)
    compiler += subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], env=env, text=True)
    pin = TOOLS / "unity_autogen" / (branch + ".commit")

    def key():
        if pin.is_file():
            commit = pin.read_text().strip()
        elif (cache / "src" / branch / ".git").is_dir():
            commit = subprocess.check_output(["git", "-C", str(cache / "src" / branch), "rev-parse", "HEAD"],
                                             text=True, env=env).strip()
        else:
            return None
        return image_key(game, dlls, branch, commit, env, compiler)

    # One writer at a time: the shell tool patches and builds in a shared
    # checkout. The Xcode project always keeps its own copy after cache eviction.
    with buildcache._lock(cache, exclusive=True):
        k = key()
        dest = project / "images"
        if k and (dest / "key").is_file() and (dest / "key").read_bytes() == k.encode():
            try:
                found = verify(str(exe), dest)
            except (SystemExit, OSError, ValueError) as error:
                print(f"Rechecking Unity images: {error}", flush=True)
            else:
                buildcache.still_used(KIND, k)
                print(f"Reusing {len(dlls)} Unity assemblies from this project", flush=True)
                step("unity", len(dlls), len(dlls))
                return found
        with tempfile.TemporaryDirectory(dir=project, prefix=".aot-") as tmp:
            folder = Path(tmp) / "images"
            folder.mkdir()
            reused = False
            if k and restore(folder, k, dlls):
                try:
                    found = verify(str(exe), folder)
                    reused = True
                except (SystemExit, OSError, ValueError) as error:
                    print(f"Rebuilding invalid Unity cache: {error}", flush=True)
            if reused:
                print(f"Reusing {len(dlls)} Unity assemblies from the shared cache", flush=True)
                step("unity", len(dlls), len(dlls))
            else:
                shutil.rmtree(folder)
                try:
                    compile_images(exe, cache, folder, branch, env, step, len(dlls))
                except SystemExit as error:
                    if (folder / "logs").exists():
                        logs = project / "failed-logs"
                        shutil.copytree(folder / "logs", logs, dirs_exist_ok=True)
                        raise SystemExit(f"Unity ARM64 compilation failed. See {logs}") from error
                    raise
                found = verify(str(exe), folder)
                current = key()
                if k and current != k:
                    raise SystemExit("Unity build inputs changed during compilation. Build again.")
                k = current
                if k:
                    buildcache.put(KIND, k, members(folder, dlls))
                shutil.rmtree(folder / "obj", ignore_errors=True)
            (folder / "detect.json").write_text(json.dumps(game, indent=1))
            (folder / "key").write_text(k or "")
            root = folder.resolve()
            libraries = [Path(p).relative_to(root) for p in found]
            old = Path(tmp) / "old"
            if dest.exists():
                dest.rename(old)
            try:
                folder.rename(dest)
            except OSError:
                if old.exists():
                    old.rename(dest)
                raise
            print(f"Unity AOT method report: {dest / 'skipped.txt'}", flush=True)
            return [str(dest / p) for p in libraries]
