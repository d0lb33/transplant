"""Compiles a file of translated code a slice at a time, which takes far less memory than the whole file at once.

The compiler keeps all of a file in memory: 1.7 GB for a usual one, and 6 GB for the largest of Satisfactory. So a Mac with
little memory could only compile a file or two at once, while most of its cores waited. Each function is compiled without
knowledge of the others in its file (tools/guest_parts.py), so its code is the same whichever of them are there.

ahead() compiles the functions of a file that are not kept yet, some at a time, and keeps them. guest_parts then puts the file
together as after a change of the translator, and compiles what cannot be kept. This is a file of its own because objects are
known by the text of guest_parts.py: a change there would make every game's again.

Nothing here can fail a build. A file that cannot be cut is compiled whole, and those that then take more memory than
tools/build_jobs.py counts on go one at a time."""
import contextlib
import fcntl
import hashlib
import os
import tempfile

import buildcache
import guest_parts

NAME = "DAISY_COMPILE_SLICES"           # 0: every file whole
SLICE = 1300 * 1000                     # characters of C, a quarter of a usual file
LARGE = 3 * SLICE                       # code this long, compiled whole, takes more than its share of the memory
LISTS = 30 * 1000 * 1000                # the same for a module's list of its functions (_map.c), which has no code


def on(env=None):
    """Whether files are cut. The functions have to be kept somewhere, so not without the cache."""
    return ((os.environ if env is None else env).get(NAME) or "").strip() != "0" and bool(buildcache.root())


def cut(functions, names):
    """These functions in groups of about SLICE characters, in their order."""
    out, size = [[]], 0
    for n in names:
        if size and size + len(functions[n]) > SLICE:
            out.append([])
            size = 0
        out[-1].append(n)
        size += len(functions[n])
    return out


def kept(asm, names):
    """{function: its text} of those in the compiler's text that are good for any file. guest_parts._compile has the same rule."""
    head, new, _ = guest_parts.pieces(asm)
    own = set(guest_parts.DEFINED.findall(asm)) - set(guest_parts.GLOBAL.findall(asm)) - set(guest_parts.DEFINED.findall(head))
    out = {}
    for n in names:
        text = guest_parts.alone(new["_" + n])
        if not any(s in own or s.startswith("l_") for s in guest_parts.SYMBOL.findall(text)):
            out[n] = text
    return out


def ahead(cc, src, obj, env=None):
    """Compiles the functions of src that are not kept yet, if they are many, and keeps them. How many slices that took, or
    None if it cannot be done."""
    try:
        with open(src, encoding="utf-8") as f:
            text = f.read()
        if len(text) <= SLICE * 3 // 2:
            return 0
        found = guest_parts.read(text)
        if not found:
            return None
        header, functions = found
        folder = os.path.dirname(os.path.abspath(src))
        base = guest_parts.identity(cc, header, folder, env)
        if not base:
            return None
        k = buildcache.key("file 1", base, next(iter(functions)))
        of = {n: hashlib.sha256(t.encode()).hexdigest()[:32] for n, t in functions.items()}
        with tempfile.TemporaryDirectory(dir=os.path.dirname(os.path.abspath(obj))) as t:
            had = guest_parts.load(k, t)
            left = [n for n in functions if of[n] not in had]
            if sum(len(functions[n]) for n in left) <= SLICE * 3 // 2:
                return 0
            parts, slices = {h: had[h] for h in of.values() if h in had}, cut(functions, left)
            for names in slices:
                part = os.path.join(t, "slice.c")
                with open(part, "w", encoding="utf-8") as f:
                    f.write(guest_parts.some_of(text, functions, names))
                _, asm = guest_parts.compiled([*cc, "-iquote", folder], part, t, env)
                if asm is None:
                    return None                         # compiled whole, it says what is wrong and where
                parts.update((of[n], p) for n, p in kept(asm, names).items())
            guest_parts.save(k, parts, t)
            return len(slices)
    except (guest_parts.Unknown, KeyError, ValueError, OSError):
        return None


@contextlib.contextmanager
def turn(src):
    """Large files that are compiled whole go one after another, over all processes: the number of compilers counts on slices."""
    if os.path.getsize(src) < (LISTS if src.endswith("_map.c") else LARGE):
        yield
        return
    with open(os.path.join(tempfile.gettempdir(), "transplant-large-file.lock"), "w") as f:
        fcntl.flock(f, fcntl.LOCK_EX)
        yield


def compile(cc, src, obj, env=None):
    """guest_parts.compile, a slice at a time where that is on"""
    if not on():
        return guest_parts.compile(cc, src, obj, env=env)
    slices = ahead(cc, src, obj, env)
    with turn(src) if slices is None else contextlib.nullcontext():
        r = guest_parts.compile(cc, src, obj, env=env)
    r.slices = slices
    return r
