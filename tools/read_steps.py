#!/usr/bin/env python3
"""Show what w64/d3d12_record.h wrote: the results of a Direct3D 12 game's drawing steps, two frames long. Needs NumPy.

  read_steps.py <Recording folder> [--out <folder>]    a line for each step, and its pictures as PNG
  read_steps.py <Recording folder> --bad               only textures with broken numbers, from the first step that wrote them

Pixels that are not a number are magenta, infinite ones are yellow. A recording is game data: keep it out of Git."""
import argparse
from pathlib import Path
import re

import numpy as np

import record_frames

LINE = re.compile(r"(\d+)\.(\d+) nan (\d+) inf (\d+) black (\d+) of (\d+) picture (\d+)x(\d+) @(\d+) (\w+) (\d+) (\w+) fmt (\d+) (\d+)x(\d+) level (\d+) slice (\d+) draws(.*?) reads(.*)")


def steps(folder):
    lines, data, frame, out = (folder / "steps.txt").read_text().splitlines(), np.memmap(folder / "steps.bin", "<f2", "r"), 0, []
    if lines[-1:] != ["done"]:
        raise SystemExit("The recording is not complete")
    for text in lines[:-1]:
        if text.startswith("shown"):
            frame += 1
            continue
        m = LINE.fullmatch(text)
        if not m:
            raise SystemExit(f"Not a line of a recording: {text[:200]}")
        n = [int(m[i]) for i in (1, 2, 3, 4, 5, 6, 7, 8, 9)]
        out.append({"frame": frame, "step": f"{n[0]}.{n[1]}", "nan": n[2], "inf": n[3], "black": n[4], "of": n[5], "kind": m[10], "slot": int(m[11]), "id": m[12], "fmt": int(m[13]), "size": (int(m[14]), int(m[15])),
                    "level": int(m[16]), "slice": int(m[17]), "names": m[18].split(), "reads": m[19].split(), "pic": data[n[8] // 2:n[8] // 2 + 4 * n[6] * n[7]].reshape(n[7], n[6], 4)})
    return out


def shown(pic, fmt):
    v = pic.astype(np.float32)
    if fmt in (252, 260, 55, 25, 10, 20):       # one channel
        v = np.repeat(v[..., :1], 4, -1)
    finite = v[..., :3][np.isfinite(v[..., :3])]
    top = max(1.0, float(np.percentile(finite, 99))) if finite.size else 1.0
    if finite.size and fmt in (252, 260, 55) and 0 < finite.max() < 0.2:
        top = float(finite.max())               # depth that is near 0
    v = v / top
    v[np.isinf(pic).any(-1)] = (1, 1, 0, 1)
    v[np.isnan(pic).any(-1)] = (1, 0, 1, 1)
    return v


def main():
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument("folder", type=Path)
    a.add_argument("--out", type=Path)
    a.add_argument("--bad", action="store_true")
    args, seen = a.parse_args(), set()
    for s in steps(args.folder):
        if args.bad and (not (s["nan"] or s["inf"]) or s["id"] in seen):
            continue
        seen.add(s["id"])
        print(f"{s['frame']} {s['step']:>8} {s['kind']:8} {s['slot']} {s['id']} fmt {s['fmt']} {s['size'][0]}x{s['size'][1]} nan {s['nan']} inf {s['inf']} black {100 * s['black'] / max(1, s['of']):.0f}% {' '.join(s['names'])[:160]} reads {' '.join(s['reads'])}")
        if args.out:
            args.out.mkdir(parents=True, exist_ok=True)
            record_frames.png(args.out / f"{s['frame']}-{s['step']}-{s['slot']}.png", shown(s["pic"], s["fmt"]))


if __name__ == "__main__":
    main()
