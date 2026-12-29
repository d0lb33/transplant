#!/bin/bash
# Run with a Unity Mono compiler prefix and a full-AOT images directory.
set -euo pipefail
. "$(cd "$(dirname "$0")" && pwd)/../ios/sandbox.sh"
prefix="$(cd "$1" && pwd)"
out="$(cd "$2" && pwd)"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
sdk=$(dotnet --list-sdks | tail -1)
csc=$(echo "$sdk" | sed -E 's/^([^ ]+) \[(.*)\]$/\2\/\1\/Roslyn\/bincore\/csc.dll/')
src="$(cd "$(dirname "$3")" && pwd)/$(basename "$3")"
cd "$tmp"
ln -s "$out"/managed/*.dll{,.dylib} .
cp "$src" Probe.cs
dotnet "$csc" -nologo -nostdlib -r:mscorlib.dll,System.dll,System.Core.dll -target:library Probe.cs
MONO_PATH="$tmp" "$prefix/bin/mono" -O=gsharedvt --aot=full,asmonly,outfile=Probe.s Probe.dll
clang -arch arm64 -dynamiclib -undefined dynamic_lookup Probe.s -o Probe.dll.dylib
cat > probe.c <<'C'
#include <mono/jit/jit.h>
#include <mono/metadata/assembly.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
extern void *mono_dl_fallback_register(void *, void *, void *, void *);
static int random_bytes(void *h, void *p, unsigned n, unsigned flags) { arc4random_buf(p, n); return 0; }
static void *load(const char *s, int flags, char **err, void *ctx) {
    return s && strcasestr(s, "bcrypt.dll") ? (void *)1 : NULL;
}
static void *symbol(void *h, const char *s, char **err, void *ctx) {
    return !strcmp(s, "BCryptGenRandom") ? random_bytes : NULL;
}
int main(int argc, char **argv) {
    mono_dl_fallback_register(load, symbol, NULL, NULL);
    mono_set_assemblies_path(argv[1]);
    mono_jit_set_aot_mode(MONO_AOT_MODE_FULL);
    MonoDomain *domain = mono_jit_init_version("probe", "v4.0.30319");
    if (!domain) return 10;
    MonoAssembly *a = mono_domain_assembly_open(domain, argv[2]);
    if (!a) return 11;
    MonoClass *klass = mono_class_from_name(mono_assembly_get_image(a), "", "Probe");
    MonoMethod *method = mono_class_get_method_from_name(klass, "Run", 0);
    MonoObject *exc = NULL, *result = mono_runtime_invoke(method, NULL, NULL, &exc);
    if (exc) { mono_print_unhandled_exception(exc); return 12; }
    if (!result || *(int *)mono_object_unbox(result)) return 13;
    puts("passed: full-AOT managed probe");
}
C
clang -arch arm64 -I"$prefix/include/mono-2.0" probe.c -L"$out/runtime" -lmono-2.0 -Wl,-rpath,"$out/runtime" -o probe
cat > entitlements.plist <<'PLIST'
<plist version="1.0"><dict><key>com.apple.security.cs.disable-library-validation</key><true/></dict></plist>
PLIST
codesign -f -s - --options runtime --entitlements entitlements.plist probe
./probe "$tmp" "$tmp/Probe.dll"
