"""Where the modules of a game are, kept between its builds.

The address of a module is all through its translated code. A module that moves is translated and compiled again, and in a
list each one's address depends on those before it: one more DLL, or a file set with another order, moved hundreds of
modules of a large game. So a game remembers the address and the number of each module (build_ios.py --places), for all its
file sets, and only a module that is new or has outgrown its place gets another one.

Without the file, or when nothing in it helps, the places are the ones a first build gives. Losing it costs time only."""
import json
import os
from pathlib import Path

VERSION = 1


def names_of(paths):
    """One name for each module: the file's, or its whole path where two modules have the same."""
    short = [os.path.basename(p.replace("\\", "/")).lower() for p in paths]
    return [p.replace("\\", "/").lower() if short.count(s) > 1 else s for p, s in zip(paths, short)]


class Record:
    def __init__(self, path=None):
        self.path = Path(path) if path else None
        self.numbers, self.at = {}, {}              # name: number, and for each system name: [address, room]
        try:
            said = json.loads(self.path.read_text()) if self.path else {}
            if said.get("version") == VERSION:
                numbers = {str(k): int(v) for k, v in said["numbers"].items()}
                at = {str(s): {str(k): [int(a), int(n)] for k, (a, n) in m.items()} for s, m in said["at"].items()}
                if len(set(numbers.values())) == len(numbers) and all(n >= 0 for n in numbers.values()):
                    self.numbers, self.at = numbers, at
        except (OSError, ValueError, KeyError, TypeError, AttributeError):
            pass

    def number(self, names):
        """A number for each module, for the names of its translated code. They are in no order."""
        following = max(self.numbers.values(), default=-1) + 1
        for name in names:
            if name not in self.numbers:
                self.numbers[name] = following
                following += 1
        return [self.numbers[n] for n in names]

    def settle(self, system, names, sizes, first, rooms, low, high, down=False, blocked=(), least=0):
        """The address of each module: where it was, or a free place. first(): the addresses of a first build. rooms: for a
        size, the distances to the next module that are tried, the widest first. blocked: (start, end) of what is not a
        module. least: what has to stay free behind one. Nothing is remembered before keep()."""
        was = self.at.get(system, {})
        if not any(n in was for n in names):
            return first()
        for held in (was, {n: was[n] for n in names if n in was}):          # those of other file sets give way first
            for n in range(len(rooms(1))):
                if at := _fit(held, names, sizes, lambda size: rooms(size)[n], low, high, down, blocked, least):
                    return at
        return first()

    def keep(self, system, names, sizes, at, rooms, high):
        """Remembers these addresses. A module of another file set keeps its place if nothing took it."""
        if not self.path:
            return
        starts = sorted(at)
        after = dict(zip(starts, [*starts[1:], high]))
        now = {n: [a, min(after[a] - a, max(rooms(size)))] for n, size, a in zip(names, sizes, at)}
        for n, (a, room) in self.at.get(system, {}).items():
            if n not in now and all(a + room <= b or b + size <= a for b, size in now.values()):
                now[n] = [a, room]
        self.at[system] = now
        self.path.parent.mkdir(parents=True, exist_ok=True)
        new = self.path.with_name(self.path.name + ".new")
        new.write_text(json.dumps({"version": VERSION, "numbers": self.numbers, "at": self.at}, indent=1))
        os.replace(new, self.path)


def _fit(held, names, sizes, room, low, high, down, blocked, least):
    """The addresses with these places held, or None if the others do not fit between them."""
    stays = {n for n, size in zip(names, sizes) if n in held and held[n][1] >= size + least
             and low <= held[n][0] and held[n][0] + size <= high
             and all(held[n][0] + size <= a or b <= held[n][0] for a, b in blocked)}
    taken = sorted([(a, a + n) for name, (a, n) in held.items() if name not in names or name in stays] + [tuple(b) for b in blocked])
    out = []
    for name, size in zip(names, sizes):
        if name in stays:
            out.append(held[name][0])
            continue
        want, edges, gaps = room(size), low, []
        for a, b in [*taken, (high, high)]:
            if min(a, high) - edges >= want:
                gaps.append((edges, min(a, high)))
            edges = max(edges, b)
        if not gaps:
            return None
        at = gaps[-1][1] - want if down else gaps[0][0]
        out.append(at)
        taken = sorted([*taken, (at, at + want)])
    return out
