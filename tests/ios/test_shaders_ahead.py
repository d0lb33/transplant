"""On a Mac shaders are made ahead of the draw that needs them, and at once for those an earlier run made (w64/d3d11.m)."""
import sandbox  # noqa: F401  first: no test uses a person's folders
from pathlib import Path
import subprocess
import tempfile
import unittest

HERE = Path(__file__).resolve().parents[2]

HELPER = r"""#!/bin/bash
while IFS=$'\t' read -r src base gs; do
    n=$(basename "$base"); echo "$n" >> "$(dirname "$0")/asked"
    [[ $n == ps_bad* ]] && { echo "fail $n: not handled"; continue; }
    printf '#include <metal_stdlib>\nfragment float4 %s() { return float4(1); }\n' "$n" > "$base.metal"
    echo '{"kind": "ps"}' > "$base.json"; echo ok
done
"""

MAIN = r"""
static id<MTLFunction> want(const char *name) { id<MTLFunction> f = nil; id b = nil; made_shader(name, "code", 4, 0, 0, 0, &f, &b); return b ? f : nil; }
static void create(const char *name) { obj o = {0}; strcpy(o.name, name); o.code = "code"; o.ncode = 4; make_ahead(&o); }
int main(int c, char **v) { @autoreleasepool {
    g_dev = MTLCreateSystemDefaultDevice(); if (!g_dev) { puts("no GPU"); return 0; }
    create("ps_0000000000000001"); create("ps_0000000000000002"); create("ps_bad0000000000003");
    [g_ahead waitUntilAllOperationsAreFinished];
    pthread_mutex_lock(&g_madem); int ready = 0; for (id k in g_made) ready += [g_made[k] count] == 2; pthread_mutex_unlock(&g_madem);
    printf("ready %d\n", ready);
    if (!want("ps_0000000000000001") || !want("ps_0000000000000002") || want("ps_bad0000000000003")) { puts("wrong shaders"); return 1; }
    if (!want("ps_0000000000000004")) { puts("a shader nobody made ahead is missing"); return 1; }
    /* asked for by many threads at once: made once, and all get it */
    __block _Atomic int got = 0; dispatch_apply(16, dispatch_get_global_queue(0, 0), ^(size_t i) { if (want("ps_0000000000000005")) got++; });
    printf("got %d\n", got); } return 0; }
"""


class ShadersAhead(unittest.TestCase):
    def test_two_runs(self):
        text = (HERE / "w64/d3d11.m").read_text()
        code = text[text.index("static id<MTLFunction> from_source("):text.index("/* A program may create thousands of shaders it never draws with, so one the library")]
        maths = text[text.index("#ifdef __aarch64__\nstatic inline uint64_t own_maths"):]
        maths = maths[:maths.index("#endif\n") + 7]
        with tempfile.TemporaryDirectory() as t:
            t = Path(t)
            (t / "Contents/Helpers").mkdir(parents=True)
            (t / "learn").mkdir()
            helper = t / "Contents/Helpers/dxshader"
            helper.write_text(HELPER)
            helper.chmod(0o755)
            (t / "a.m").write_text(f'#include "{HERE}/runtime/small_formats.h"\n'
                                    "#import <Metal/Metal.h>\n#import <QuartzCore/QuartzCore.h>\n#include <pthread.h>\n#include <spawn.h>\n#include <signal.h>\n"
                                   "extern char **environ;\nstatic id<MTLDevice> g_dev;\ntypedef struct { char name[64]; const void *code; uint64_t ncode; } obj;\n" + maths + code + MAIN)
            subprocess.run(["clang", "-w", "-fno-objc-arc", "-framework", "Metal", "-framework", "Foundation", "-framework", "QuartzCore", t / "a.m", "-o", t / "a"], check=True)

            def run():
                r = subprocess.run([t / "a"], capture_output=True, text=True, timeout=60, env={"W64_LEARN_DIR": str(t / "learn"), "HOME": str(t), "PATH": "/usr/bin:/bin"})
                if "no GPU" in r.stdout:
                    self.skipTest("no GPU")
                self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
                return r
            r = run()
            self.assertIn("ready 2\n", r.stdout)
            self.assertIn("got 16\n", r.stdout)
            asked = (t / "Contents/Helpers/asked").read_text().split()
            self.assertEqual(sorted(asked), [f"ps_000000000000000{i}" for i in (1, 2, 4, 5)] + ["ps_bad0000000000003"])
            r = run()
            self.assertIn("4 shaders of earlier runs are made ahead", r.stderr)
            self.assertIn("ready 4\n", r.stdout)      # the two this run creates, and the two it has not asked for yet
            asked = (t / "Contents/Helpers/asked").read_text().split()
            self.assertEqual(len(asked), 6)           # only the one that cannot be made is tried again


if __name__ == "__main__":
    unittest.main()
