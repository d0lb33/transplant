"""Private configuration storage. Call writers with the port lock held.
The schema is independent of the desktop release and the runtime ABI."""
import json
import os
from pathlib import Path
import re
import shutil
import tempfile
import time
import zipfile

import game_place
from game_place import Problem

SCHEMA = 3
PORT = "port.json"
SETS = "variants64.json"
FILES = ("modules.args", "options.args", "scan.json", SETS, PORT)
PENDING = ".configuration-pending"
OPTIONAL = ("launcher", "launcher_files", "skip_launcher", "prepared_shaders", "libraries")
KNOWN = {"schemaVersion", "architecture", "activeFileSet", "moduleOrder", "title", "folder", "exe", "steam",
         "steam_app_id", "files", "launch", "menu_escape", "touch", "game_files", *OPTIONAL}


def read(path):
    try:
        value = json.loads(path.read_bytes())
    except (ValueError, OSError) as e:
        raise Problem(f"Cannot read {path.name}: {e}")
    if not isinstance(value, dict):
        raise Problem(f"Invalid configuration in {path.name}")
    return value


def version(value, file):
    v = value.get("schemaVersion", value.get("version", 1) if file == SETS else 1)
    if type(v) is not int or v < 1:
        raise Problem(f"Invalid schema version in {file}")
    if v > SCHEMA:
        raise Problem(f"{file} uses schema {v}. This version of Transplant supports up to {SCHEMA}. Open with a newer version to edit.")
    return v


def inspect(dest):
    """Reject future schemas before changing either file, even for a 32-bit port."""
    return {file: version(read(dest / file), file) for file in (PORT, SETS) if (dest / file).exists()}


def upgrade(port, sets):
    """Migrate in memory. v1 used external_data, v2 had named sets, v3 has one selection in port.json."""
    p, s = dict(port), dict(sets)
    pv, sv = version(p, PORT), version(s, SETS)
    if sv == 1:
        s.pop("version", None)
        s.setdefault("active", "")
        sv = 2
    if pv == 1:
        p.setdefault("game_files", "blocks" if p.pop("external_data", True) else "inside")
        pv = 2
    if pv == 2:
        p["architecture"] = {32: "x86", 64: "x64"}.get(p.pop("bits", None))
        if p.get("mac_profile") and p["architecture"] == "x64":
            p["architecture"] = "mac-" + p.pop("mac_arch", "arm64")
        p["steam"] = {"mode": p.get("steam")}
        p["activeFileSet"] = s.get("active") or "Original"
        p["schemaVersion"] = 3
    if sv == 2:
        s.pop("active", None)
        s["schemaVersion"] = 3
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
    if version(p, PORT) < 3:
        return dict(p)
    out = {k: v for k, v in p.items() if k not in ("schemaVersion", "architecture", "activeFileSet", "moduleOrder")}
    if not isinstance(p.get("steam"), dict):
        raise Problem("Invalid Steam configuration")
    out.update(bits={"x86": 32, "x64": 64, "mac-arm64": 64, "mac-x86_64": 64}.get(p.get("architecture")), steam=p["steam"].get("mode"))
    if p.get("architecture") == "mac-x86_64":
        out["mac_arch"] = "x86_64"
    return out


def load(dest):
    return upgrade(read(dest / PORT), read(dest / SETS) if (dest / SETS).exists() else {"variants": {}})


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


def legacy(dest, files, out):
    """Export a standalone copy for the last unversioned desktop app, without game content."""
    p = json.loads(files[PORT])
    s = json.loads(files[SETS]) if SETS in files else {"variants": {}}
    if p.pop("libraries", None):
        raise Problem("The older engine cannot choose a game's libraries. Nothing was exported.")
    if (p.keys() - KNOWN or p["steam"].keys() - {"mode"} or s.keys() - {"schemaVersion", "variants"}
            or any(v.keys() - {"exe", "steam", "appID", "files", "choices", "label"} for v in s["variants"].values())):
        raise Problem("The older engine may not understand additional settings. Nothing was exported.")
    if p["architecture"] == "x86" and s["variants"]:
        raise Problem("The older engine has file sets for 64-bit games only. Nothing was exported.")
    if any(v["files"] for v in s["variants"].values()):
        raise Problem("Imported files need this port’s private copies. They cannot be included in a settings export.")
    files[PORT] = encode(flat(p))
    if SETS in files:
        files[SETS] = encode(dict(version=1, active="" if p["activeFileSet"] == "Original" else p["activeFileSet"],
                                  variants=s["variants"]))
    out = Path(out).expanduser().resolve()
    if out.suffix.lower() != ".zip" or out.is_relative_to(Path(p["folder"]).resolve()) or out.is_relative_to(dest):
        raise Problem("Choose a new .zip outside the game and port folders")
    if out.exists():
        raise Problem("Choose a new name for the configuration export")
    with tempfile.NamedTemporaryFile(dir=out.parent, delete=False) as tmp:
        try:
            with zipfile.ZipFile(tmp, "w", compression=zipfile.ZIP_DEFLATED) as z:
                for name, body in files.items():
                    z.writestr(name, body)
            tmp.close()
            # Removable drives may not support hard links. Never overwrite an existing export.
            with open(out, "xb") as target:
                try:
                    with open(tmp.name, "rb") as source:
                        shutil.copyfileobj(source, target)
                    target.flush()
                    os.fsync(target.fileno())
                except BaseException:
                    out.unlink(missing_ok=True)
                    raise
        finally:
            Path(tmp.name).unlink(missing_ok=True)
