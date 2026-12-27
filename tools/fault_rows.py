"""Link the fault tables of ARM64 translations without a Mach-O section per PE64 module."""
from itertools import groupby
from pathlib import Path
import re


def _prefix(pair):
    # The source path survives renumbering of objects and replacement of a DLL.
    match = re.fullmatch(r"(m[0-9]+)_a64", Path(pair[0]).parent.name)
    return match[1] + "a" if match else None


def link_inputs(directory, pairs, *, partial=False):
    """Clang arguments in the original (source, object) order, for either -r or the final link.

    lift_a64 emits PC-relative rows in __TEXT,__mNa and a map referring to
    section$start/end. Asking ld to synthesize hundreds of these boundaries
    overflows its custom section index. Instead, name the boundaries ourselves
    at each change of module, even if one emitted no rows. Clang assembles the
    small markers for the same target as the link. The original objects and
    their relocations stay intact, including those restored from the cache.
    """
    groups = [(prefix, [obj for _, obj in group]) for prefix, group in groupby(pairs, _prefix)]
    if sum(prefix is not None for prefix, _ in groups) < 2:
        return [obj for _, objects in groups for obj in objects]

    args, seen = [], set()
    if partial:
        # ld -r otherwise retains duplicate ltmp labels on the merged rows.
        # The final link can then reject their PC-relative relocations with
        # "invalid r_symbolnum". Give just these temporaries unique names,
        # keeping named guest blocks available for crash and profile reports.
        strip = Path(directory) / "row_temporaries.txt"
        strip.write_text("ltmp*\n")
        args.extend(["-Xlinker", "-non_global_symbols_strip_list", "-Xlinker", strip])
    previous = None

    def boundary(following):
        marker = Path(directory) / f"rows_{previous or 'begin'}_{following or 'end'}.s"
        # One input without this directive makes ld -r treat the entire
        # program as one atom, leaving no room for ARM64 branch islands.
        # Keep every shard's rows in the combined section, even those
        # reached only by walking forward from a module's start label.
        lines = [".subsections_via_symbols", ".section __TEXT,__a64rows,regular,no_dead_strip", ".p2align 2"]
        for side, prefix in (("end", previous), ("start", following)):
            if prefix:
                symbol = f"section${side}$__TEXT$__{prefix}"
                lines.extend([f".private_extern {symbol}", f"{symbol}:"])
        marker.write_text("\n".join(lines) + "\n")
        args.append(marker)

    for prefix, objects in groups:
        if previous or prefix:
            boundary(prefix)
        if prefix:
            if prefix in seen:
                raise ValueError(f"Objects for {prefix} must be contiguous for fault recovery")
            seen.add(prefix)
            args.append(f"-Wl,-rename_section,__TEXT,__{prefix},__TEXT,__a64rows")
        args.extend(objects)
        previous = prefix
    if previous:
        boundary(None)
    return args
