"""Compiles a file of translated code and keeps each of its functions, so that the next version of the file compiles only
those that changed.

One file has thousands of functions (pe2mac/lift_a64.py), and takes half a minute. After a change of the translator nearly
every file differs, but in a few functions. Each function is compiled on its own: the others in its file are only names to
it (A64_OWN in the file's header), so its code depends on its own text and on the headers and options. That makes the
assembler text of a function good for any file that has the same function, and a file made from kept functions does the same
as one compiled whole. Nearly always it is the same to the last byte: now and then the compiler gives two registers of a
function the other way round, by what came before it in the file (one of 4,258 functions in a file of Satisfactory).

A function is not kept if it uses something that the compiler made for that file alone, such as a copy of a helper or a
table of constants. Anything unexpected in the compiler's text means that the file is compiled whole, as before."""
import hashlib
import json
import os
import re
import subprocess
import tempfile
import zlib

import buildcache
import sign_masks

KIND = "guest-parts"
# As lift_a64.py writes them: nothing but a function's last line starts with a brace
FUNCTION = re.compile(r"^A64_OWN\((\w+)\) \{\n.*?^\}\n", re.M | re.S)
DECLARED = re.compile(r'^__attribute__\(\(visibility\("hidden"\)\)\) A64_BLOCK void (\w+)\(A64_PARAMS\);\n', re.M)
HEADER = re.compile(r'/\*[^\n]*\*/\n#include "([\w.]+)"\n')
END = re.compile(r"^[ \t]*; -- End function\n", re.M)
BEGIN = re.compile(r"; -- Begin function (\S+)")
# The last lines before the functions
FIRST = re.compile(r"^[ \t]*\.build_version[^\n]*\n(?:[ \t]*\.section[ \t]+__TEXT,__text,[^\n]*\n)?", re.M)
LABEL = re.compile(r"\b(L[A-Za-z_]+?|l[A-Z]{3})(\d+)(_\d+)?\b")
COMMENT = re.compile(r"[ \t]*;.*")
DEFINED = re.compile(r"^([A-Za-z_][\w.$]*):", re.M)
GLOBAL = re.compile(r"^[ \t]*\.globl[ \t]+(\S+)", re.M)
SYMBOL = re.compile(r"(?<![\w.$])(?:_|l_)[\w.$]+")
MARK = "\x01"                   # where the number of the function goes in a label
SECTION = re.compile(r"^[ \t]*\.(?:section[ \t]+(\S+)|(text)\b)", re.M)
CODE = "__TEXT,__text,regular,pure_instructions"
JOINS = "# ---- putting a file together"


class Unknown(Exception):
    """The text is not as expected: the file is compiled whole."""


def read(text):
    """(the header's name, {function: its text} in order) of one file, or None if it is another kind of file"""
    head = HEADER.match(text)
    if not head:
        return None
    rest = text[head.end():]
    out = {m[1]: m[0] for m in FUNCTION.finditer(rest)}
    if not out or DECLARED.sub("", FUNCTION.sub("", rest)).strip():
        return None                                                     # something here is not a function
    return head[1], out


def some_of(text, functions, names):
    """The file with these functions only."""
    body = "".join(functions[n] + "\n" for n in names)
    used = set(re.findall(r"\w+", body))
    return HEADER.match(text)[0] + "".join(m[0] for m in DECLARED.finditer(text) if m[1] in used) + body


def pieces(asm):
    """(what comes before the first function, {function: its text}, what comes after the last) of the compiler's text"""
    first = [m.end() for m in FIRST.finditer(asm)]
    if len(first) != 1:
        raise Unknown("no start")
    at = first[0]
    head, found, section = asm[:at], {}, CODE
    for m in END.finditer(asm):
        part = asm[at:m.end()]
        names = BEGIN.findall(part)
        if len(names) != 1 or names[0] in found:
            raise Unknown("not one function")
        named = SECTION.findall(part)
        if section != CODE and not SECTION.match(part):
            raise Unknown("a function in another section")
        if named:
            section = named[-1][0] or CODE
        found[names[0]] = part
        at = m.end()
    if "-- Begin function" in asm[at:]:
        raise Unknown("no end")
    return head, found, asm[at:]


def alone(part):
    """A function's text without comments, its labels numbered by itself."""
    part, seen = COMMENT.sub("", part), {}
    if '"' in part:                                 # a ; in a string is no comment
        raise Unknown("text in a function")

    def label(m):
        if m[3]:                                    # LBB<function>_<n>
            return m[1] + MARK + m[3]
        return m[1] + MARK + "_" + str(seen.setdefault(m[0], len(seen)))
    return "\n".join(line for line in LABEL.sub(label, part).split("\n") if line) + "\n"


def compiled(cc, src, folder, env):
    """(CompletedProcess, the compiler's text with the constants of sign_masks.py), the text None if it failed"""
    out = os.path.join(folder, "whole.s")
    r = subprocess.run([*cc, "-S", src, "-o", out], capture_output=True, text=True, encoding="utf-8", errors="replace", env=env)
    if r.returncode:
        return r, None
    with open(out, encoding="utf-8", errors="surrogateescape", newline="") as f:
        asm = f.read()
    if "fneg" in asm:
        asm = sign_masks.fix(asm)[0]
    return r, asm


def shaped():
    """The part of this file that decides what is kept of a function. A change after it, in how a file is put together from
    them, leaves them good. The objects do depend on all of it (buildcache._after)."""
    with open(__file__, encoding="utf-8") as f:
        return f.read().split("\n" + JOINS)[0]


# ---- putting a file together ------------------------------------------------------------------------------------------

def identity(cc, header, folder, env):
    """A key for all that a function's code depends on but its own text, or None."""
    driver = buildcache._driver_of(cc, env)
    if driver is None:
        return None
    with tempfile.TemporaryDirectory() as t:
        probe = os.path.join(t, "header.c")
        with open(probe, "w") as f:
            f.write(f'#include "{header}"\n')
        got = buildcache._preprocessed([*cc, "-iquote", folder], probe, (), env)
    if not got:
        return None
    found = buildcache._cc1(driver)
    # for iOS and for a Mac Catalyst app the functions are the same, and only what comes before them names the system
    return buildcache.key("parts 1", *(found[0] if found else (driver,)), buildcache._LINE.sub(b"", got[1]),
                          shaped(), ("file", sign_masks.__file__))


# Before each function. The one before it, now another than in the compiler's text, can end in the section of its jump table,
# and in a large game a call does not reach from there to the code
START = f"\t.section\t{CODE}\n"


def load(k, folder):
    """{hash of a function: its text} that is kept for a file"""
    path = os.path.join(folder, "kept")
    if not buildcache.get(KIND, k, {"parts": path}):
        return {}
    try:
        with open(path, "rb") as f:
            said = json.loads(zlib.decompress(f.read()))
        return said if isinstance(said, dict) else {}
    except (OSError, ValueError, zlib.error):
        return {}


def save(k, parts, folder):
    path = os.path.join(folder, "new")
    with open(path, "wb") as f:
        f.write(zlib.compress(json.dumps(parts).encode(), 6))
    buildcache.put(KIND, k, {"parts": path})


def compile(cc, src, obj, env=None):
    """sign_masks.compile, with the functions that did not change taken from the last build. The result has kept: how many"""
    try:
        with open(src, encoding="utf-8") as f:
            text = f.read()
        found = read(text) if buildcache.root() else None
        r = found and _compile(cc, src, obj, env, text, *found)
        if r:
            return r
    except (Unknown, ValueError, OSError):
        pass
    return sign_masks.compile(cc, src, obj, env=env)


def _compile(cc, src, obj, env, text, header, functions):
    folder = os.path.dirname(os.path.abspath(src))
    base = identity(cc, header, folder, env)
    if not base:
        return None
    # A file is known by its first function: its number changes when one before it is split at another place
    k = buildcache.key("file 1", base, next(iter(functions)))
    of = {n: hashlib.sha256(t.encode()).hexdigest()[:32] for n, t in functions.items()}
    with tempfile.TemporaryDirectory(dir=os.path.dirname(os.path.abspath(obj))) as t:
        had = load(k, t)
        left = [n for n in functions if of[n] not in had]
        part = src
        if len(left) < len(functions):
            part = os.path.join(t, "left.c")
            with open(part, "w", encoding="utf-8") as f:
                f.write(some_of(text, functions, left))
        r, asm = compiled([*cc, "-iquote", folder], part, t, env)
        if asm is None:
            return None                                 # compiled whole, it says what is wrong and where
        head, new, tail = pieces(asm)
        if not {"_" + n for n in left} <= new.keys():
            raise Unknown("a function is missing")
        extra = [p for n, p in new.items() if n[1:] not in functions]           # helpers of this file alone
        everywhere = set(GLOBAL.findall(asm)) | set(DEFINED.findall(head))
        own = set(DEFINED.findall(asm)) - everywhere
        parts, keep = {}, {}
        for n in left:
            parts[n] = alone(new["_" + n])
            used = set(SYMBOL.findall(parts[n]))
            if not any(s in own or s.startswith("l_") for s in used):
                keep[of[n]] = parts[n]
        with open(os.path.join(t, "all.s"), "w", encoding="utf-8", errors="surrogateescape", newline="") as f:
            f.write(head)
            for i, n in enumerate(functions):
                f.write(START + (parts[n] if n in parts else had[of[n]]).replace(MARK, str(i)))
            for i, p in enumerate(extra, len(functions)):
                f.write(START + alone(p).replace(MARK, str(i)))
            f.write(tail)
        r = subprocess.run([*cc, "-c", os.path.join(t, "all.s"), "-o", obj], capture_output=True, text=True, encoding="utf-8",
                           errors="replace", env=env)
        if r.returncode:
            raise Unknown(r.stderr[:200])
        if left:
            save(k, {**{of[n]: had[of[n]] for n in functions if of[n] in had}, **keep}, t)
        r.kept, r.parts = len(functions) - len(left), k
        return r
