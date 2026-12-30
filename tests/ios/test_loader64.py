"""Circular imports must be callable from the first TLS callback and DllMain."""
import sandbox  # noqa: F401  first: no test uses a person's folders
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class Loader(unittest.TestCase):
    def test_system_image_logging_and_function_lookup(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "images"
            probe.with_suffix(".c").write_text(r"""
#include "w64.h"
#include <assert.h>
const w64_mod *const app_mods[] = {NULL};
int w64_plugin_mode;
void w64_main_service(void) {}
void *w64_module(const char *);
void *w64_proc(void *, const char *);
static void fiber_values(void) {
    void *k = w64_module("kernel32");
    uint32_t *error = (uint32_t *)(w64_teb() + 0x68);
    *error = 3456;
    assert(!w64_proc(k, "TransplantAbsentExport") && *error == 127);
    *error = 3456;
    uint32_t (*alloc)(void *) = w64_proc(k, "FlsAlloc");
    int (*set)(uint32_t, void *) = w64_proc(k, "FlsSetValue");
    void *(*get)(uint32_t) = w64_proc(k, "FlsGetValue");
    void *(*get2)(uint32_t) = w64_proc(k, "FlsGetValue2");
    int (*release)(uint32_t) = w64_proc(k, "FlsFree");
    assert(alloc && set && get && get2 && release && *error == 3456);
    uint32_t i = alloc(NULL);
    assert(i != UINT32_MAX);
    *error = 3456;
    assert(!get2(i) && *error == 3456);
    assert(set(i, k));
    *error = 3456;
    assert(get2(i) == k && *error == 3456);
    assert(get(i) == k && *error == 0);
    assert(release(i));
}
int main(void) {
    w64_init();
    fiber_values();
    const volatile unsigned char *a = w64_module("ntdll");
    const volatile unsigned char *b = w64_module("kernelbase");
    assert(a && b && a != b);
    assert(a[0] == 'M' && a[1] == 'Z' && a[64] == 'P');
    assert(a == w64_module("ntdll.dll"));
}
""")
            subprocess.run(["clang", "-arch", "arm64", "-O1", "-w", "-undefined", "dynamic_lookup",
                            *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            probe.with_suffix(".c"),
                            *(ROOT / "w64" / f for f in ("a64glue.c", "k32.c", "loader.c", "disk_memory.c")),
                            "-o", probe], check=True)
            for level in ("0", "1", "2"):
                run = subprocess.run([probe], capture_output=True, text=True, timeout=10,
                                     env=dict(os.environ, W64_MODULE_LOG=level))
                self.assertEqual(run.returncode, 0, run.stderr)
                self.assertEqual(run.stderr.count("first access to system image"), int(level == "2"))
                if level == "2":
                    self.assertIn("first access to system image ntdll.dll", run.stderr)
                    self.assertNotIn("process attach thread", run.stderr)

    def test_circular_imports(self):
        with tempfile.TemporaryDirectory() as tmp:
            probe = Path(tmp) / "probe"
            subprocess.run(["clang", "-arch", "arm64", "-O2",
                            *(f"-I{ROOT / d}" for d in ("w64", "runtime", "runtime/arm64")),
                            Path(__file__).with_name("loader64.c"), ROOT / "w64/loader.c",
                            "-o", probe], check=True)
            for mode in ("direct", "delay", "defer", "plan", "plan-delay", "plan-defer",
                         "plan-log", "static", "plan-static", "plan-static-missing",
                         "helper", "plan-helper", "plan-helper-untranslated", "plan-helper-host",
                         "plan-helper-absent", "plan-helper-missing"):
                with self.subTest(mode=mode):
                    log = mode == "plan-log"
                    run = subprocess.run([probe, mode], capture_output=True, text=True, timeout=10,
                                         env=dict(os.environ, W64_MODULE_LOG="1" if log else "0", W64_ATTACH_LOG=""))
                    self.assertNotIn("w64: attach ", run.stderr)
                    self.assertEqual((run.returncode, run.stdout), (0, "passed\n"), run.stderr)
                    if log:
                        for dll in ("a.dll", "b.dll"):
                            self.assertIn(f"callback during process attach of {dll} (TLS)", run.stderr)
                            self.assertIn(f"returned from plugin during process attach of {dll} (DllMain)", run.stderr)
                        self.assertIn("enter during process attach of plugin.dll (DllMain)", run.stderr)
                        self.assertNotIn("worker during", run.stderr)
                        self.assertNotIn("outside during", run.stderr)
                    else:
                        self.assertNotIn("during process attach", run.stderr)
                    if mode == "plan-static-missing":
                        self.assertIn("w64: missing shlwapi.dll!unknown in game.exe", run.stderr)
                    else:
                        self.assertNotIn("w64: missing ", run.stderr)
                    if "helper" in mode:
                        if "missing" in mode:
                            self.assertIn("needs missing a.dll!missing", run.stderr)
                        if "absent" in mode:
                            self.assertIn("cannot load selected provider for absent.dll", run.stderr)
                    elif "plan" in mode and "static" not in mode:
                        self.assertEqual(run.stderr.count("provider broken.dll failed"), 1)
            run = subprocess.run([probe, "plan"], capture_output=True, text=True, timeout=10,
                                 env=dict(os.environ, W64_MODULE_LOG="0", W64_ATTACH_LOG="B.DLL"))
            self.assertEqual(run.returncode, 0, run.stderr)
            trace = [line for line in run.stderr.splitlines() if line.startswith("w64: attach ")]
            self.assertTrue(trace)
            self.assertTrue(all(line.startswith("w64: attach b.dll ") for line in trace))
            self.assertNotIn("worker_only", run.stderr)
            self.assertNotIn("nested_only", run.stderr)
            self.assertIn("in_tls calls=1", run.stderr)
            self.assertIn("requested=512 result=other last-error=2->2", run.stderr)
            self.assertIn("CreateFileW access=0x80000000 share=0x3 result=all-ones last-error=0->2", run.stderr)
            self.assertIn("CreateFileW calls=1 rax-zero=0 rax-all-ones=1 last-error-changes=1", run.stderr)
            self.assertIn("MessageBox calls=65 ungrouped=0 omitted-details=14", run.stderr)
            self.assertIn("returned calls=65", run.stderr)
            self.assertIn("GetModuleFileNameW min-capacity=32 max-length=31 full=1", run.stderr)
            self.assertIn("K32GetModuleFileNameExA min-capacity=16 max-length=33 full=1", run.stderr)
            self.assertEqual(run.stderr.count("recent #"), 24)
            self.assertIn("recent #65 w_KERNEL32_K32GetModuleFileNameExA rax=other last-error=2->122", run.stderr)


if __name__ == "__main__":
    unittest.main()
