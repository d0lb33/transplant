#!/usr/bin/env python3
"""Record a few frames of a running 64-bit Direct3D 11 game and say where a picture that flashes first goes wrong.

  record_frames.py <container or log folder> [--frames 40] [--out DIR]   ask the running game for a recording, then compare it
  record_frames.py --read <Recording folder> [--out DIR]                 compare one that is there

Hold the camera still while it records. The steps of a frame whose picture differs from the same step of the other frames are
listed first to last, with what the draws of the first one had that was different. Recordings are game data: keep them out of Git."""
import argparse, collections, re, struct, sys, time, zlib
from pathlib import Path

import numpy as np

PIC = re.compile(r"p (\d+) (\w+) (\d+) (\d+) (\d+) (\d+) (\d+) (\d+) @(\d+)")


def read(folder):
    """The frames: each a list of passes, a pass a dict with its lines and pictures by slot; and the pictures shown."""
    lines = (folder / "draws.txt").read_text(errors="replace").splitlines()
    if not lines or lines[-1] != "done":
        raise SystemExit("the recording is not complete")
    data = np.memmap(folder / "data.bin", dtype=np.uint8, mode="r")
    frames, now, by, shown = [], [], {}, {}
    current = {"no": 0, "lines": [], "pics": {}}
    now.append(current)
    for line in lines:
        if line.startswith("pass "):
            current = {"no": int(line[5:]), "lines": [], "pics": {}}
            now.append(current)
            by[(len(frames), current["no"])] = current
        elif line.startswith("frame "):
            frames.append(now)
            current = {"no": 0, "lines": [], "pics": {}}
            now = [current]
        elif m := PIC.match(line):
            f, what, slot, w, h, fmt, tw, th, at = (int(x) if x.isdigit() else x for x in m.groups())
            pic = np.frombuffer(data[at:at + w * h * 8].tobytes(), dtype="<f2").reshape(h, w, 4).astype(np.float32)
            if what == "shown":
                shown[f] = pic
            elif (f, what) in by:
                by[(f, what)]["pics"][slot] = (pic, (slot, fmt, tw, th))
        elif line != "done" and not line.startswith(("late ", "b ")):
            current["lines"].append(line)
    return frames, shown


def aligned(frames):
    """Passes that are the same step of each frame: by their targets and how many with those targets came before."""
    steps, order = collections.defaultdict(dict), {}
    for f, passes in enumerate(frames):
        seen = collections.Counter()
        for i, p in enumerate(passes):
            if not p["pics"]:
                continue
            key = tuple(sorted(v[1] for v in p["pics"].values()))
            key = (key, seen[key])
            seen[key[0]] += 1
            steps[key][f] = p
            order.setdefault(key, []).append(i)
    return sorted(steps.items(), key=lambda kv: np.median(order[kv[0]]))


def odd(pics, least=0.002):
    """The frames whose picture is far from the usual one: {frame: share of it that differs}."""
    names = sorted(pics)
    if len(names) < 4:
        return {}
    a = np.nan_to_num(np.stack([pics[f] for f in names]), nan=0, posinf=1e4, neginf=-1e4)
    usual = np.median(a, axis=0)
    spread = np.median(np.abs(a - usual), axis=0)
    far = (np.abs(a - usual) > 8 * spread + 0.08 * np.abs(usual) + 0.03).any(axis=-1)
    share = far.mean(axis=(1, 2))
    return {f: float(s) for f, s in zip(names, share) if s > least and s > 3 * np.median(share)}


def draws(p):
    """The draws of a pass by what they draw: shaders, count and buffers, not what is in their constants."""
    out = collections.defaultdict(list)
    for line in p["lines"]:
        w = line.split()
        if w[0] not in ("d", "left", "k"):
            continue
        names = [x for x in w if x[:3] in ("vs_", "ps_", "cs_")]
        out[(tuple(names), *w[1:5])].append(line)
    return out


def differ(a, b, most=12):
    """What the draws of pass a have that those of b do not."""
    x, y, said = draws(a), draws(b), []
    for k in x:
        if len(x[k]) != len(y.get(k, [])):
            said.append(f"      {len(x[k])} times here, {len(y.get(k, []))} there: {' '.join(k[0])} n={k[1]} first={k[3]} base={k[4]}")
    for k in y:
        if k not in x:
            said.append(f"      0 times here, {len(y[k])} there: {' '.join(k[0])} n={k[1]} first={k[3]} base={k[4]}")
    for k in x:
        for one, two in zip(x[k], y.get(k, [])):
            p, q = [re.sub(r"@\d+", "", w) for w in one.split()], [re.sub(r"@\d+", "", w) for w in two.split()]
            if p[0] != q[0]:
                said.append(f"      {p[0]} here, {q[0]} there: {' '.join(k[0])}")
            d = [f"{u}  (there {v})" for u, v in zip(p[1:], q[1:]) if u != v]
            if d:
                said.append(f"      {' '.join(k[0])} n={k[1]}: " + "; ".join(d))
    return said[:most] + ([f"      and {len(said) - most} more"] if len(said) > most else [])


def png(path, pic):
    v = (np.clip(np.nan_to_num(pic[..., :3]), 0, 1) * 255).astype(np.uint8)
    raw = b"".join(b"\0" + row.tobytes() for row in v)
    part = lambda n, d: struct.pack(">I", len(d)) + n + d + struct.pack(">I", zlib.crc32(n + d))
    path.write_bytes(b"\x89PNG\r\n\x1a\n" + part(b"IHDR", struct.pack(">IIBBBBB", v.shape[1], v.shape[0], 8, 2, 0, 0, 0)) + part(b"IDAT", zlib.compress(raw, 6)) + part(b"IEND", b""))


def compare(folder, out):
    frames, shown = read(folder)
    out.mkdir(parents=True, exist_ok=True)
    for f, pic in shown.items():
        png(out / f"shown-{f:03}.png", pic)
    flash = odd(shown)
    print(f"{len(frames)} frames, {sum(len(p) for p in frames)} passes, {sum(len(p['lines']) for f in frames for p in f)} draws and copies")
    print("shown pictures that differ:", ", ".join(f"{f} ({s:.1%})" for f, s in flash.items()) or "none")
    marked = sum(1 for f in frames for p in f for x in p["lines"] if "!" in x)
    left = sum(1 for f in frames for p in f for x in p["lines"] if x.startswith("left"))
    print(f"draws with an object the program had let go of: {marked}; draws left out: {left}")
    late = [x[5:] for x in (folder / "draws.txt").read_text(errors="replace").splitlines() if x.startswith("late ")]
    print(f"constants that changed before the GPU was done with their draw: {len(late)}; given to the GPU wrong: "
          f"{sum(x.count('!bound') for f in frames for p in f for x in p['lines'])}")
    for x in late[:20]:
        print("  changed before the GPU was done:", x)
    first, said = {}, 0
    for (key, n), by in aligned(frames):
        slots = sorted({s for p in by.values() for s in p["pics"]})
        for slot in slots:
            pics = {f: p["pics"][slot][0] for f, p in by.items() if slot in p["pics"]}
            for f, share in odd(pics).items():
                said += 1
                name = f"pass {by[f]['no']} of frame {f}, target {slot} {by[f]['pics'][slot][1][1:]}, the {n + 1}. with these targets"
                if said <= 40:
                    print(f"  differs in {share:.1%}: {name}")
                if f not in first:
                    first[f] = (by, slot, name)
    for f, (by, slot, name) in list(first.items())[:6]:
        others = [g for g in by if g not in first and slot in by[g]["pics"]] or [g for g in by if g != f and slot in by[g]["pics"]]
        near = min(others, key=lambda g: abs(g - f))
        png(out / f"first-{f:03}-odd.png", by[f]["pics"][slot][0])
        png(out / f"first-{f:03}-usual.png", by[near]["pics"][slot][0])
        print(f"  frame {f} first differs in {name}; against frame {near}:")
        print("\n".join(differ(by[f], by[near])) or "      its draws had the same")
    return first


def ask(folder, frames):
    logs = next((p for p in (folder, folder / "DAISY Logs", folder / "Data/Documents/DAISY Logs") if (p / "Current.log").exists()), None)
    if not logs:
        raise SystemExit(f"no Current.log in {folder}")
    done = logs / "Recording/draws.txt"
    before = done.stat().st_mtime if done.exists() else 0
    (logs / "record").write_text(f"{frames}\n")
    for _ in range(600):
        time.sleep(0.2)
        if done.exists() and done.stat().st_mtime > before:
            with done.open("rb") as f:
                f.seek(max(0, done.stat().st_size - 5))
                if f.read() == b"done\n":
                    return done.parent
    raise SystemExit("the game recorded nothing: is it running and drawing with Direct3D 11?")


if __name__ == "__main__":
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument("folder", type=Path)
    a.add_argument("--read", action="store_true")
    a.add_argument("--frames", type=int, default=40)
    a.add_argument("--out", type=Path)
    o = a.parse_args()
    where = o.folder if o.read else ask(o.folder, o.frames)
    compare(where, o.out or where / "compared")
