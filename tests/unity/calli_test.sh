#!/bin/bash
# An indirect unmanaged call must have a wrapper in the AOT image and a stable
# identity across compiler and runtime processes. Run on Apple silicon with .NET 6+.
# Usage: bash tests/unity/calli_test.sh <cache>/build/unity-2022.3-mbe/prefix-compiler-arm64 <out>
set -euo pipefail
. "$(cd "$(dirname "$0")" && pwd)/../ios/sandbox.sh"
prefix="$(cd "$1" && pwd)"
out="$(cd "$2" && pwd)"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
sdk=$(dotnet --list-sdks | tail -1)
csc=$(echo "$sdk" | sed -E 's/^([^ ]+) \[(.*)\]$/\2\/\1\/Roslyn\/bincore\/csc.dll/')
cd "$tmp"
cp "$out"/managed/mscorlib.dll{,.dylib} .
cat > Call.cs <<'CS'
using System;
public static unsafe class Call {
    public static int Run(IntPtr fn) => ((delegate* unmanaged[Cdecl]<int,int,int>)fn)(11, 31);
}
CS
dotnet "$csc" -nologo -nostdlib -r:mscorlib.dll -unsafe -target:library Call.cs
MONO_PATH="$tmp" "$prefix/bin/mono" -O=gsharedvt --aot=full,asmonly,print-skipped,outfile=Call.s Call.dll
clang -arch arm64 -dynamiclib -undefined dynamic_lookup Call.s -o Call.dll.dylib
cat > probe.c <<'C'
#include <mono/jit/jit.h>
#include <mono/metadata/assembly.h>
#include <stdio.h>
static int add(int a, int b) { return a + b; }
int main(int argc, char **argv) {
    mono_set_assemblies_path(argv[1]);
    mono_jit_set_aot_mode(MONO_AOT_MODE_FULL);
    MonoDomain *d = mono_jit_init_version("calli", "v4.0.30319");
    if (!d) return 1;
    MonoAssembly *assembly = mono_domain_assembly_open(d, argv[2]);
    if (!assembly) return 2;
    MonoClass *klass = mono_class_from_name(mono_assembly_get_image(assembly), "", "Call");
    MonoMethod *method = mono_class_get_method_from_name(klass, "Run", 1);
    void *fn = add, *args[] = {&fn};
    MonoObject *exc = NULL, *result = mono_runtime_invoke(method, NULL, args, &exc);
    if (exc || !result || *(int *)mono_object_unbox(result) != 42) return 3;
    puts("passed: full AOT indirect callback returned 42");
}
C
clang -arch arm64 -I"$prefix/include/mono-2.0" probe.c -L"$out/runtime" -lmono-2.0 -Wl,-rpath,"$out/runtime" -o probe
# Hardened runtime, ad-hoc test libraries, no entitlement to allocate executable memory.
cat > entitlements.plist <<'PLIST'
<plist version="1.0"><dict><key>com.apple.security.cs.disable-library-validation</key><true/></dict></plist>
PLIST
codesign -f -s - --options runtime --entitlements entitlements.plist probe
./probe "$tmp" "$tmp/Call.dll"
