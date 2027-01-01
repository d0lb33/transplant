"""Microsoft's own installers of the libraries that Windows games expect (tools/ms_runtime.py), straight from Microsoft.

Transplant may not give these libraries to others, and nobody should have to know what a DLL is. So a build gets the installer
that has what a game lacks, takes the libraries out and keeps the installer in the Transplant folder's Cache for the next game.
Nothing is installed or run. Each file has to have the size and checksum from here: an address that serves another file, or a
download that broke off, is never used.

Only a build goes online, inside allowed(). A scan says that a library comes from Microsoft, and writes nothing."""
import contextlib
import hashlib
import os
import shutil
import urllib.request

import places

MICROSOFT = "Microsoft"                 # where a library came from, for the app and the log
_VS = "https://download.visualstudio.microsoft.com/download/pr/"
_MS = "https://download.microsoft.com/download/"
# (version of Visual C++ or "directx", whether for 64-bit programs): address, size, SHA-256
PACKAGES = {
    ("80", False): (_MS + "8/B/4/8B42259F-5D70-43F4-AC2E-4B208FD8D66A/vcredist_x86.EXE", 2710520, "8648c5fc29c44b9112fe52f9a33f80e7fc42d10f3b5b42b2121542a13e44adfd"),
    ("80", True): (_MS + "8/B/4/8B42259F-5D70-43F4-AC2E-4B208FD8D66A/vcredist_x64.EXE", 3179000, "4487570bd86e2e1aac29db2a1d0a91eb63361fcaac570808eb327cd4e0e2240d"),
    ("90", False): (_MS + "5/D/8/5D8C65CB-C849-4025-8E95-C3966CAFD8AE/vcredist_x86.exe", 4483040, "8742bcbf24ef328a72d2a27b693cc7071e38d3bb4b9b44dec42aa3d2c8d61d92"),
    ("90", True): (_MS + "5/D/8/5D8C65CB-C849-4025-8E95-C3966CAFD8AE/vcredist_x64.exe", 5211080, "c5e273a4a16ab4d5471e91c7477719a2f45ddadb76c7f98a38fa5074a6838654"),
    ("100", False): (_MS + "1/6/5/165255E7-1014-4D0A-B094-B6A430A6BFFC/vcredist_x86.exe", 8993744, "99dce3c841cc6028560830f7866c9ce2928c98cf3256892ef8e6cf755147b0d8"),
    ("100", True): (_MS + "1/6/5/165255E7-1014-4D0A-B094-B6A430A6BFFC/vcredist_x64.exe", 10277328, "f3b7a76d84d23f91957aa18456a14b4e90609e4ce8194c5653384ed38dada6f3"),
    ("110", False): (_MS + "1/6/B/16B06F60-3B20-4FF2-B699-5E9B7962F9AE/VSU_4/vcredist_x86.exe", 6554576, "b924ad8062eaf4e70437c8be50fa612162795ff0839479546ce907ffa8d6e386"),
    ("110", True): (_MS + "1/6/B/16B06F60-3B20-4FF2-B699-5E9B7962F9AE/VSU_4/vcredist_x64.exe", 7186992, "681be3e5ba9fd3da02c09d7e565adfa078640ed66a0d58583efad2c1e3cc4064"),
    ("120", False): (_VS + "10912113/5da66ddebb0ad32ebd4b922fd82e8e25/vcredist_x86.exe", 6510136, "53b605d1100ab0a88b867447bbf9274b5938125024ba01f5105a9e178a3dcdbd"),
    ("120", True): (_VS + "10912041/cee5d6bca2ddbcd039da727bf4acb48a/vcredist_x64.exe", 7200744, "a4bba7701e355ae29c403431f871a537897c363e215cafe706615e270984f17c"),
    ("140", False): (_VS + "ced55bd0-7b56-4221-832d-ba87f2f40e8c/0C09F2611660441084CE0DF425C51C11E147E6447963C3690F97E0B25C55ED64/VC_redist.x86.exe", 13953392,
                     "0c09f2611660441084ce0df425c51c11e147e6447963c3690f97e0b25c55ed64"),
    ("140", True): (_VS + "ced55bd0-7b56-4221-832d-ba87f2f40e8c/CC0FF0EB1DC3F5188AE6300FAEF32BF5BEEBA4BDD6E8E445A9184072096B713B/VC_redist.x64.exe", 25635768,
                    "cc0ff0eb1dc3f5188ae6300faef32bf5beeba4bdd6e8e445a9184072096b713b"),
    ("directx", False): (_MS + "8/4/A/84A35BF1-DAFE-4AE8-82AF-AD2AE20B6B14/directx_Jun2010_redist.exe", 100275120, "053f76dcbb28802e23341b6a787e3b0791c0fa5c8d4d011b1044172dbf89c73b"),
}


class Unavailable(places.Problem):
    """The build cannot go on without the download. Says what to do."""


told = None                             # what allowed() was given, while a build runs


@contextlib.contextmanager
def allowed(progress):
    """Missing libraries are fetched in this block. progress: called with (product, bytes done, bytes in all)."""
    global told
    told = progress
    try:
        yield
    finally:
        told = None


def whole(path, size, sha):
    try:
        if os.path.getsize(path) != size:
            return False
        with open(path, "rb") as f:
            return hashlib.file_digest(f, "sha256").hexdigest() == sha
    except OSError:
        return False


def get(key, product):
    """The installer as a file. It is fetched once for all games."""
    url, size, sha = PACKAGES[key]
    at = places.cache("microsoft") / f"{key[0]}-{'x64' if key[1] else 'x86'}-{sha[:8]}.exe"
    if whole(at, size, sha):
        return at
    part, why = at.with_name(f"{at.name}.{os.getpid()}.part"), ""
    try:
        at.parent.mkdir(parents=True, exist_ok=True)
        if places.testing() and url.startswith("https:"):
            raise OSError("a test does not go online")
        if shutil.disk_usage(at.parent).free < size + (200 << 20):
            raise OSError("the disk is almost full")
        print(f"Getting {product} from Microsoft: {url}", flush=True)
        with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "Transplant"}), timeout=60) as r, open(part, "wb") as f:
            done = 0
            while done <= size and (piece := r.read(1 << 20)):
                f.write(piece)
                done += len(piece)
                told(product, min(done, size), size)
        if not whole(part, size, sha):
            raise OSError("what arrived is not the file it should be")
        os.replace(part, at)
        return at
    except (OSError, ValueError) as e:          # what urllib raises is one of these
        why = str(getattr(e, "reason", "") or e)
    finally:
        part.unlink(missing_ok=True)
    raise Unavailable(f"This game needs {product}, and it could not be downloaded from Microsoft ({why}). Check the internet connection, then build again. "
                      "If you have the file, you can also add it on the game's page under Advanced")
