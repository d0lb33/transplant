#!/usr/bin/env python3
"""The library that lets an app make Direct3D 12 shaders on the device (w64/dxil_metal.cpp).

  dxil_kit.py <sdk> [<library>]     sdk: iphoneos, iphonesimulator, maccatalyst or macosx

It holds dxil-spirv (MIT) and SPIRV-Cross (Apache 2.0 or MIT), which other projects maintain. Their sources are not in this
repository: the first build that needs them fetches the commits named here from GitHub, checks that it got exactly those,
and keeps them in Cache/dxil of the shared folder (tools/places.py). DAISY_DXIL_CACHE names another folder. Nothing in them runs during a build
except the compiler."""
from concurrent.futures import ThreadPoolExecutor
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(HERE / "tools"))
import places  # noqa: E402

SOURCES = {     # folder: (where from, commit). dxil-spirv's own list of submodules names the other three
    "dxil-spirv": ("https://github.com/HansKristian-Work/dxil-spirv.git", "5544e4080ad9d13863be6c2809b627a183d99c6e"),
    "dxil-spirv/third_party/SPIRV-Cross": ("https://github.com/KhronosGroup/SPIRV-Cross.git", "c8eacd0f807daa80d7c80762eda6343b03f50c9b"),
    "dxil-spirv/third_party/spirv-headers": ("https://github.com/KhronosGroup/SPIRV-Headers.git", "f6f78c717057ac7f5f3ea021f3f962aaf9d4da7e"),
    "dxil-spirv/subprojects/dxbc-spirv": ("https://github.com/doitsujin/dxbc-spirv.git", "ffb2ce3d07acbeebcc0599a6de97c6972a5cea4e"),
}
MINIMUM = "18.0"
D, X = "dxil-spirv", "dxil-spirv/subprojects/dxbc-spirv"
QUIET = ["-fno-exceptions", "-fno-rtti"]
MAIN = ["-I" + D, "-I" + D + "/bc", "-I" + D + "/debug", "-I" + D + "/util", "-I" + D + "/third_party/glslang-spirv", "-I" + D + "/third_party/spirv-headers/include/spirv/unified1", "-DAMD_EXTENSIONS", "-DHAVE_LLVMBC"]
DXBC = ["-std=c++17", "-I" + X, "-I" + X + "/ir", "-DDXBC_SPV_ENABLE_SM5"]
PARTS = [       # folder, files (none: every .cpp), flags
    (D, "descriptor_qa spirv_module spirv_module_instrumentation memory_stream llvm_bitcode_parser dxil_converter cfg_structurizer cfg_structurizer_debug cfg_structurizer_operations "
        "cfg_structurizer_passes cfg_structurizer_traversal node_pool node dxil_parser dxil_spirv_c", ["-std=c++14", *QUIET, *MAIN]),
    (D + "/opcodes", "", ["-std=c++14", *QUIET, *MAIN]),
    (D + "/opcodes/dxil", "", ["-std=c++14", *QUIET, *MAIN]),
    (D + "/bc", "value instruction function context type module module_dxbc_ir metadata disassembler", [*DXBC, *QUIET, "-I" + D + "/bc", "-I" + D + "/debug", "-I" + D + "/util", "-I" + D + "/third_party/bc-decoder", "-DHAVE_LLVMBC"]),
    (D + "/debug", "logging", ["-std=c++14", "-I" + D + "/debug"]),
    (D + "/util", "thread_local_allocator", ["-std=c++14", *QUIET, "-I" + D + "/util"]),
    (D + "/third_party/glslang-spirv", "SpvBuilder", ["-std=c++14", *MAIN]),
    (D + "/third_party/bc-decoder", "llvm_decoder", ["-std=c++14", "-I" + D + "/util"]),
    (X + "/dxbc", "", DXBC), (X + "/ir", "", DXBC), (X + "/ir/passes", "", DXBC), (X + "/util", "", DXBC),
    (D + "/third_party/SPIRV-Cross", "spirv_cross spirv_cfg spirv_cross_parsed_ir spirv_parser spirv_glsl spirv_msl", ["-std=c++14"]),
]

LICENSES = [("dxil-spirv", D + "/LICENSE.MIT"), ("dxbc-spirv", X + "/LICENSE"), ("SPIRV-Cross", D + "/third_party/SPIRV-Cross/LICENSE"),
            ("SPIRV-Headers", D + "/third_party/spirv-headers/LICENSE"), ("SpvBuilder of glslang", D + "/third_party/glslang-spirv/SpvBuilder.cpp"),
            ("LLVM decoder of RenderDoc", D + "/third_party/bc-decoder/llvm_decoder.cpp")]


def cache_folder():
    return Path(os.environ.get("DAISY_DXIL_CACHE") or places.cache("dxil"))


def fetch(cache=None):
    """the folder with the sources, exactly as named above"""
    cache = cache or cache_folder()
    name = hashlib.sha256(repr(sorted(SOURCES.items())).encode()).hexdigest()[:16]
    place = cache / f"sources-{name}"
    if place.is_dir():
        return place
    cache.mkdir(parents=True, exist_ok=True)
    print("Fetching dxil-spirv and SPIRV-Cross from GitHub, once", flush=True)
    with tempfile.TemporaryDirectory(dir=cache) as t:
        env = dict(os.environ, GIT_TERMINAL_PROMPT="0")
        for folder, (url, commit) in SOURCES.items():
            at = Path(t) / "new" / folder
            at.mkdir(parents=True, exist_ok=True)

            def git(*a):
                return subprocess.run(["git", "-C", at, *a], check=True, capture_output=True, text=True, env=env).stdout.strip()
            git("init", "-q")
            try:
                git("fetch", "-q", "--depth", "1", url, commit)
            except subprocess.CalledProcessError as e:
                raise ConnectionError(f"The shader translator could not be fetched from {url}. Check the internet connection, or turn off Make missing DirectX 12 graphics while playing. {e.stderr.strip()[:200]}") from None
            git("-c", "advice.detachedHead=false", "checkout", "-q", commit)
            if git("rev-parse", "HEAD") != commit:
                raise RuntimeError(f"{url} did not give commit {commit}")
            shutil.rmtree(at / ".git")
        try:
            (Path(t) / "new").rename(place)
        except OSError:
            if not place.is_dir():      # another build was first
                raise
    return place


def target(sdk):
    name = {"maccatalyst": "macosx"}.get(sdk, sdk)
    path = subprocess.run(["xcrun", "--sdk", name, "--show-sdk-path"], check=True, capture_output=True, text=True).stdout.strip()
    triple = "arm64-apple-macos13.0" if sdk == "macosx" else f"arm64-apple-ios{MINIMUM}" + {"iphonesimulator": "-simulator", "maccatalyst": "-macabi"}.get(sdk, "")
    return name, ["-target", triple, "-isysroot", path]


def terms(path):
    """a license file, or the comment that a source file starts with"""
    text = path.read_text(errors="replace")
    if path.suffix != ".cpp":
        return text
    lines = text.splitlines()
    end = next(i for i, line in enumerate(lines) if not line.startswith(("//", "/*", " *")))
    return "\n".join(line.strip("/* ") for line in lines[:end]).strip()


def put(sdk, folder):
    """the library in a project's folder, and the licenses of what is in it for the app. -> (library, licenses)"""
    lib, words = Path(folder) / f"libdxilmetal-{sdk}.a", Path(folder) / "ShaderTranslatorLicenses.txt"
    made, src = library(sdk), fetch()
    if not lib.is_file() or lib.read_bytes() != made.read_bytes():
        shutil.copyfile(made, lib)
    words.write_text("\n\n".join(f"{name}\n\n{terms(src / file)}" for name, file in LICENSES))
    return lib, words


def compiled(name, flags, src, todo, out):
    """an archive of these files"""
    common = [*flags, "-Os", "-DNDEBUG", "-w", "-fvisibility=hidden", "-fvisibility-inlines-hidden", "-DDXIL_SPV_PUBLIC_API="]
    with tempfile.TemporaryDirectory(dir=out.parent) as t, ThreadPoolExecutor(max(1, (os.cpu_count() or 4) - 2)) as pool:
        def one(i):
            f, extra = todo[i]
            o = Path(t) / f"{i:03}_{f.stem}.o"
            r = subprocess.run(["xcrun", "--sdk", name, "clang++", *common, *extra, "-c", f, "-o", o], cwd=src, capture_output=True, text=True)
            if r.returncode:
                raise RuntimeError(f"{f.name}: {r.stderr[:2000]}")
            return o
        joined(name, pool.map(one, range(len(todo))), out)


def joined(name, parts, out):
    with tempfile.TemporaryDirectory(dir=out.parent) as t:
        made = Path(t) / "lib.a"
        subprocess.run(["xcrun", "--sdk", name, "libtool", "-static", "-no_warning_for_no_symbols", "-o", made, *parts], check=True)
        made.rename(out)


def library(sdk, cache=None):
    """the static library for this SDK, made if need be. Link it with libc++"""
    cache = cache or cache_folder()
    name, flags = target(sdk)
    compiler = subprocess.run(["xcrun", "--sdk", name, "clang++", "--version"], check=True, capture_output=True, text=True).stdout

    def key(*what):
        return hashlib.sha256(repr((compiler, flags, what)).encode()).hexdigest()[:16]
    base = cache / f"libdxilbase-{sdk}-{key(sorted(SOURCES.items()), PARTS)}.a"
    own = HERE / "w64" / "dxil_metal.cpp"
    out = cache / f"libdxilmetal-{sdk}-{key(base.name, own.read_bytes(), own.with_suffix('.h').read_bytes())}.a"
    if out.is_file():
        return out
    src = fetch(cache)
    if not base.is_file():
        todo = [(f, extra) for folder, names, extra in PARTS for f in [src / folder / f"{n}.cpp" for n in names.split()] or sorted((src / folder).glob("*.cpp"))]
        print(f"Compiling the Direct3D 12 shader translator for {sdk}, once ({len(todo)} files)", flush=True)
        compiled(name, flags, src, todo, base)
    with tempfile.TemporaryDirectory(dir=cache) as t:
        mine = Path(t) / "own.a"
        compiled(name, flags, src, [(own, ["-std=c++17", "-I" + D, "-I" + D + "/third_party/SPIRV-Cross"])], mine)
        joined(name, [base, mine], out)
    for kept, pattern in ((base, f"libdxilbase-{sdk}-*.a"), (out, f"libdxilmetal-{sdk}-*.a")):
        for old in cache.glob(pattern):
            if old != kept:
                old.unlink(missing_ok=True)
    return out


if __name__ == "__main__":
    if len(sys.argv) not in (2, 3) or sys.argv[1] not in ("iphoneos", "iphonesimulator", "maccatalyst", "macosx"):
        sys.exit(__doc__)
    made = library(sys.argv[1])
    if len(sys.argv) == 3:
        shutil.copyfile(made, sys.argv[2])
    print(made)
