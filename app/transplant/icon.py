#!/usr/bin/env python3
"""Draws Transplant's icon: a game controller's D-pad that has taken root and grows two leaves, in front of a rising sun.

  app/transplant/icon.py              writes Transplant.icon, which Icon Composer opens and actool compiles
  app/transplant/icon.py --look <folder>    also renders every look with Icon Composer's own tool, into one sheet

The system adds the glass, highlights and shadows, and makes the clear and tinted looks from the greys given here."""
import json
from pathlib import Path
import shutil
import subprocess
import sys

HERE = Path(__file__).resolve().parent
ICON = HERE / "Transplant.icon"
MIDDLE, CROSS = 512, 640            # of the D-pad


def colour(text, alpha=1):
    return "srgb:" + ",".join(f"{int(text[i:i + 2], 16) / 255:.5f}" for i in (0, 2, 4)) + f",{alpha:.5f}"


def grey(white):
    return f"extended-gray:{white:.5f},1.00000"


def gradient(top, bottom):
    return {"linear-gradient": [top, bottom], "orientation": {"start": {"x": 0.5, "y": 0}, "stop": {"x": 0.5, "y": 1}}}


def svg(*shapes):
    return ('<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">'
            + "".join(f'<path fill="#fff" fill-rule="evenodd" d="{d}"/>' for d in shapes) + "</svg>\n")


def circle(x, y, r):
    return f"M{x - r} {y}a{r} {r} 0 1 0 {2 * r} 0a{r} {r} 0 1 0 {-2 * r} 0z"


def pad(half, reach, up, corner, inner):
    """A plus with round ends, and a little round in its inner corners. Its upper arm is short: the leaves grow from it."""
    x, y, h, r, c, i = MIDDLE, CROSS, half, reach, corner, inner
    side, short = r - h - c - i, up - h - c - i
    return (f"M{x - h + c} {y - up}h{2 * (h - c)}a{c} {c} 0 0 1 {c} {c}v{short}a{i} {i} 0 0 0 {i} {i}h{side}a{c} {c} 0 0 1 {c} {c}"
            f"v{2 * (h - c)}a{c} {c} 0 0 1 {-c} {c}h{-side}a{i} {i} 0 0 0 {-i} {i}v{side}a{c} {c} 0 0 1 {-c} {c}h{-2 * (h - c)}a{c} {c} 0 0 1 {-c} {-c}"
            f"v{-side}a{i} {i} 0 0 0 {-i} {-i}h{-side}a{c} {c} 0 0 1 {-c} {-c}v{-2 * (h - c)}a{c} {c} 0 0 1 {c} {-c}h{side}a{i} {i} 0 0 0 {i} {-i}v{-short}a{c} {c} 0 0 1 {c} {-c}z")


def arrow(turn):
    """The mark on an arm of the pad, pointing outward: 0 is right, 1 down, 2 left."""
    points = [(196, -34), (196, 34), (244, 0)]
    for _ in range(turn):
        points = [(-y, x) for x, y in points]
    (ax, ay), (bx, by), (cx, cy) = [(MIDDLE + x, CROSS + y) for x, y in points]
    return f"M{ax} {ay}L{bx} {by}L{cx} {cy}z"


SHAPES = {
    "leaf-right": svg("M514 500C484 306 584 146 850 116C888 112 906 130 902 166C874 426 730 546 548 526Q517 522 514 500Z"),
    "leaf-left": svg("M512 548C508 412 416 288 206 278C174 277 160 294 164 326C190 510 336 602 484 574Q513 568 512 548Z"),
    "pad": svg(pad(100, 304, 190, 50, 26)),
    "arrows": svg(*map(arrow, range(3))),
    "sun": svg(circle(512, 930, 640)),
}


def layer(name, fill, mono, dark=None, **more):
    fills = [{"value": fill}] + ([{"appearance": "dark", "value": dark}] if dark else []) + [{"appearance": "tinted", "value": {"solid": grey(mono)}}]
    return {"name": name, "image-name": name + ".svg", "glass": True, "fill-specializations": fills, **more}


def group(name, *layers, shadow=0.5, clear=0.0, blur=None):
    return {"name": name, "layers": list(layers), "lighting": "individual", "specular": True, "shadow": {"kind": "neutral", "opacity": shadow},
            "translucency": {"enabled": clear > 0, "value": clear}, **({"blur-material": blur} if blur else {})}


def icon():
    return {
        "fill-specializations": [{"value": gradient(colour("F0366F"), colour("FFA05C"))},
                                 {"appearance": "dark", "value": gradient(colour("3A1D3F"), colour("150B1E"))},
                                 {"appearance": "tinted", "value": "system-dark"}],
        "groups": [
            group("Leaves", layer("leaf-right", gradient(colour("C8F560"), colour("35C46A")), 1.0),
                  layer("leaf-left", gradient(colour("8DEB6A"), colour("17A35F")), 0.86), shadow=0.45, clear=0.18),
            group("D-pad", layer("arrows", {"solid": colour("8E84B8")}, 0.3, dark={"solid": colour("6A5C8C")}, glass=False), layer("pad", gradient(colour("3B3558"), colour("1B1730")), 0.62,
                  dark=gradient(colour("F6EFFF"), colour("B9ADD6"))), shadow=0.5),
            group("Sun", layer("sun", gradient(colour("FFE79A"), colour("FF9F5A")), 0.22, dark=gradient(colour("FF9D5C"), colour("D93A72"))), shadow=0.2, clear=0.35),
        ],
        "supported-platforms": {"squares": "shared"},
    }


def write(to=ICON):
    shutil.rmtree(to, ignore_errors=True)
    (to / "Assets").mkdir(parents=True)
    for name, text in SHAPES.items():
        (to / "Assets" / f"{name}.svg").write_text(text)
    (to / "icon.json").write_text(json.dumps(icon(), indent=1) + "\n")


def look(folder):
    folder.mkdir(parents=True, exist_ok=True)
    xcode = Path(subprocess.run(["xcode-select", "-p"], capture_output=True, text=True).stdout.strip()).parent
    tool = xcode / "Applications/Icon Composer.app/Contents/Executables/ictool"
    looks = "Default Dark ClearLight ClearDark TintedLight TintedDark".split()
    jobs = [subprocess.Popen([tool, ICON, "--export-image", "--output-file", folder / f"{r}-{s}.png", "--platform", "macOS", "--rendition", r, "--width", str(s),
                              "--height", str(s), "--scale", "1", "--design-generation", "27", "--tint-color", "0.6", "--tint-strength", "1"], stdout=subprocess.DEVNULL)
            for r in looks for s in (512, 128, 32, 16)]
    if any(j.wait() for j in jobs):
        sys.exit("Icon Composer's tool could not draw it")
    cell = lambda r: f'<td><img src="{r}-512.png" width=300><br><img src="{r}-128.png" width=64> <img src="{r}-32.png" width=32> <img src="{r}-16.png" width=16><p>{r}</td>'
    (folder / "sheet.html").write_text('<body style="font:14px system-ui;background:linear-gradient(120deg,#9ab,#cde 50%,#345);text-align:center"><table>'
                                       + "".join("<tr>" + "".join(map(cell, looks[i:i + 3])) for i in (0, 3)) + "</table>")


if __name__ == "__main__":
    write()
    if sys.argv[1:2] == ["--look"]:
        look(Path(sys.argv[2]))
