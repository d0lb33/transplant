"""Private configuration storage. Call writers with the port lock held.
The schema is independent of the desktop release and the runtime ABI."""
import json
import os
from pathlib import Path
import re
import tempfile
import time

import game_place
from game_place import Problem

SCHEMA = 3
PORT = "port.json"
SETS = "variants64.json"
FILES = ("modules.args", "options.args", "scan.json", SETS, PORT)
PENDING = ".configuration-pending"
OPTIONAL = ("launcher", "launcher_files", "skip_launcher", "prepared_shaders", "libraries")


def read(path):
    try:
        value = json.loads(path.read_bytes())
    except (ValueError, OSError) as e:
        raise Problem(f"Cannot read {path.name}: {e}")
    if not isinstance(value, dict):
        raise Problem(f"Invalid configuration in {path.name}")
    return value


def version(value, file):
    v = value.get("schemaVersion")
    if type(v) is int and v > SCHEMA:
        raise Problem(f"{file} uses schema {v}. This version of Transplant supports up to {SCHEMA}. Open with a newer version to edit.")
    if type(v) is not int or v != SCHEMA:
        raise Problem(f"{file} is not from this version of Transplant, which cannot use it. Add the game again")
    return v


def inspect(dest):
    """Reject other schemas before changing either file, even for a 32-bit port."""
    return {file: version(read(dest / file), file) for file in (PORT, SETS) if (dest / file).exists()}


def from_form(values):
    """port.json from the flat form that the app sends. It says nothing of file sets."""
    p = dict(values)
    p["architecture"] = {32: "x86", 64: "x64"}.get(p.pop("bits", None))
    if p.get("mac_profile") and p["architecture"] == "x64":
        p["architecture"] = "mac-" + p.pop("mac_arch", "arm64")
    return {**p, "schemaVersion": SCHEMA, "steam": {"mode": p.get("steam")}, "activeFileSet": "Original"}


def valid(port, sets):
    """Copies of both, or a Problem."""
    p, s = dict(port), dict(sets)
    version(p, PORT)
    version(s, SETS)
    if not isinstance(p.get("steam"), dict) or p.get("architecture") not in ("x86", "x64", "mac-arm64", "mac-x86_64"):
        raise Problem("Invalid Steam settings or game architecture")
    name, variants = p.get("activeFileSet"), s.get("variants")
    if not isinstance(variants, dict) or not isinstance(name, str) or not name:
        raise Problem("Invalid file set selection")
    mac = p["architecture"].startswith("mac-")
    if mac != ("mac_profile" in p) or (mac and (variants or name != "Original")):
        raise Problem("Invalid Mac profile or file set")
    if name != "Original" and name not in variants:
        raise Problem("The selected file set is missing")
    for label, value in variants.items():
        if (not label or label.lower() == "original" or not isinstance(value, dict)
                or not isinstance(value.get("exe"), str) or not isinstance(value.get("files"), dict)
                or not isinstance(value.get("choices"), dict)
                or value.get("steam") not in ("game", "none", "account", "off", "bridge", "custom")
                or type(value.get("appID", 0)) is not int or not isinstance(value.get("label", ""), str)
                or any(mode not in ("guest", "host", "data", "absent") for mode in value["choices"].values())
                or any(not isinstance(sha, str) or not re.fullmatch("[a-f0-9]{64}", sha) for sha in value["files"].values())):
            raise Problem(f"Invalid settings for file set {label}")
    return p, s


def flat(p):
    """The builder and the desktop form still use the compact values."""
    if "schemaVersion" not in p:
        return dict(p)
    out = {k: v for k, v in p.items() if k not in ("schemaVersion", "architecture", "activeFileSet", "moduleOrder")}
    if not isinstance(p.get("steam"), dict):
        raise Problem("Invalid Steam configuration")
    out.update(bits={"x86": 32, "x64": 64, "mac-arm64": 64, "mac-x86_64": 64}.get(p.get("architecture")), steam=p["steam"].get("mode"))
    if p.get("architecture") == "mac-x86_64":
        out["mac_arch"] = "x86_64"
    return out


def no_sets():
    return {"schemaVersion": SCHEMA, "variants": {}}


def load(dest):
    return valid(read(dest / PORT), read(dest / SETS) if (dest / SETS).exists() else no_sets())


def merge(old, incoming):
    # An absent optional field in a Swift form means that it was reset. Other
    # keys may belong to a different editor. Retain them, including Steam extensions.
    data = {k: v for k, v in old.items() if k not in OPTIONAL}
    data.update(incoming)
    data["steam"] = {**old.get("steam", {}), **incoming["steam"]}
    return data


def encode(value):
    return (json.dumps(value, indent=1, ensure_ascii=False, sort_keys=True) + "\n").encode()


def snapshot(dest):
    history = dest / "history"
    history.mkdir(exist_ok=True)
    stamp = str(time.time_ns())
    with tempfile.TemporaryDirectory(dir=history) as tmp:
        for file in FILES:
            path = dest / file
            if path.is_file():
                replace(Path(tmp) / file, path.read_bytes())
        os.rename(tmp, history / stamp)
    return stamp


def snapshots(dest):
    return sorted((d.name for d in (dest / "history").glob("*") if d.name.isdigit() and
                   not d.is_symlink() and (d / PORT).is_file()), reverse=True)


def replace(path, data):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as out:
        try:
            out.write(data)
            out.flush()
            os.fsync(out.fileno())
            out.close()
            os.replace(out.name, path)
        finally:
            Path(out.name).unlink(missing_ok=True)


def recover(dest):
    """The old files stay available until the last replacement has succeeded."""
    pending = dest / PENDING
    if not pending.exists():
        return
    stamp = pending.read_text()
    backup = dest / "history" / stamp
    if not stamp.isdigit() or backup.is_symlink() or not backup.is_dir():
        raise Problem("Cannot locate the interrupted configuration's backup")
    for file in FILES:
        path, saved = dest / file, backup / file
        if saved.exists():
            data = saved.read_bytes()
            if not path.exists() or path.read_bytes() != data:
                replace(path, data)
        else:
            path.unlink(missing_ok=True)
    pending.unlink()


def commit(dest, files, backup=None):
    changes = {file: files[file] for file in FILES if file in files
               and (not (dest / file).exists() or (dest / file).read_bytes() != files[file])}
    if not changes:
        return
    stamp = backup or snapshot(dest)
    game_place.write(dest / PENDING, stamp)
    try:
        for file, data in changes.items():
            replace(dest / file, data)
        (dest / PENDING).unlink()
    except BaseException:
        recover(dest)
        raise
