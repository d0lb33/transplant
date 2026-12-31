"""How many files a build translates or compiles at once.

Translating a large module takes many gigabytes, and compiling a translated file one or two, so each has its own limit.
start() is called right before a pool begins and measures the free memory then. It never changes what a build makes: keep
these counts out of cache keys and compiler options."""
from dataclasses import dataclass
import json
import os
import re
import subprocess
import sys

import guest_slices

GB = 1 << 30
# memory one worker takes, and the cores left for the rest of the Mac. A compiler of translated C peaked at 2.05 GB with
# 0.2 GB for the Python that starts it. One large module can take 8 GB to translate.
PHASES = {"translate": (8 * GB, 0), "compile": (5 * GB // 2, 2)}
SLICED = GB                 # for one that compiles files a slice at a time (guest_slices.py): it peaked at 0.93 GB with its Python
UNKNOWN = {"translate": 1, "compile": 2}        # when the free memory cannot be read


@dataclass(frozen=True)
class Choice:
    workers: int
    source: str         # "auto", or the variable that set it
    reason: str         # what the limit was: tasks, cores, memory, setting, or memory unknown
    fits: int = 0       # what the memory has room for, 0 if unknown


def free_memory(text=None):
    """Bytes a build can take now, from vm_stat. Purgeable pages are left out: they are in the other counts already.
    ValueError if it cannot be read: a Mac that runs out of memory restarts, so a guess has to be low."""
    if text is None:
        try:
            text = subprocess.run(["/usr/bin/vm_stat"], capture_output=True, text=True, timeout=10).stdout
        except (OSError, subprocess.SubprocessError) as e:
            raise ValueError(f"vm_stat: {e}") from None
    size = re.search(r"page size of (\d+) bytes", text)
    pages = dict(re.findall(r"^Pages (free|inactive|speculative):\s+(\d+)", text, re.M))
    if not size or len(pages) != 3:
        raise ValueError("vm_stat gave no page counts")
    return int(size[1]) * sum(map(int, pages.values()))


def setting(phase, env=None):
    """(variable, number) a person set for this phase, or None for automatic. The phase's own variable goes before
    DAISY_JOBS, also when it is 0: that phase is then automatic."""
    env = os.environ if env is None else env
    for name in (f"DAISY_{phase.upper()}_JOBS", "DAISY_JOBS"):
        text = (env.get(name) or "").strip()
        if not text:
            continue
        if not re.fullmatch(r"[0-9]{1,6}", text):
            raise ValueError(f"{name} is {text!r}. Use a whole number, or 0 for automatic")
        return (name, int(text)) if int(text) else None


def check(env=None):
    """Refuses a wrong setting before the work starts, not after an hour of translating."""
    for phase in PHASES:
        setting(phase, env)


def choose(phase, tasks, cores, free, manual=None, sliced=False):
    """The number of workers for tasks. free: bytes, or None if unknown. manual: what setting() gave. sliced: files are
    compiled a slice at a time."""
    each, spare = PHASES[phase]
    if sliced and phase == "compile":
        each = SLICED
    fits = max(1, free * 3 // 4 // each) if free is not None else 0
    if tasks < 1:
        return Choice(0, "auto", "tasks", fits)
    if manual:
        return Choice(min(tasks, manual[1]), manual[0], "setting" if manual[1] <= tasks else "tasks", fits)
    limits = [(tasks, "tasks"), (max(1, cores - spare), "cores"), (fits, "memory") if fits else (UNKNOWN[phase], "memory unknown")]
    n, reason = min(limits, key=lambda limit: limit[0])
    return Choice(n, "auto", reason, fits)


def start(phase, tasks, sdk, most=None):
    """The number of workers for a pool that starts now, at least 1, written to the log as one line of JSON. most: a limit
    of the caller's own, for automatic choices."""
    try:
        manual = setting(phase)
    except ValueError as e:
        raise SystemExit(f"error: {e}") from None
    try:
        free = free_memory()
    except ValueError as e:
        free = None
        print(f"warning: cannot read the free memory ({e})", file=sys.stderr, flush=True)
    sliced = phase == "compile" and guest_slices.on()
    c = choose(phase, tasks, os.cpu_count() or 4, free, manual, sliced)
    if most and not manual and most < c.workers:
        c = Choice(most, c.source, "module size", c.fits)
    if not c.workers:
        return 1
    if manual and c.fits and c.workers > c.fits:
        print(f"warning: {manual[0]} starts {c.workers} at once, but the free memory has room for about {c.fits}", file=sys.stderr, flush=True)
    print("@JOBS " + json.dumps({"phase": phase, "sdk": sdk, "workers": c.workers, "tasks": tasks,
                                 "source": c.source, "reason": c.reason, **({"sliced": True} if sliced else {})}), flush=True)
    return c.workers


def note(record, line):
    """Puts one @JOBS line in the record of a build. "jobs" stays what it always was, the number of compilers."""
    said = json.loads(line.removeprefix("@JOBS "))
    record.setdefault("workers", []).append(said)
    if said["phase"] == "compile":
        record["jobs"] = max(record.get("jobs") or 0, said["workers"])
