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
using System.Runtime.InteropServices;
sealed class MonoPInvokeCallbackAttribute : Attribute {
    public MonoPInvokeCallbackAttribute(Type type) {}
}
public static unsafe class Call {
    public static int Run(IntPtr fn) => ((delegate* unmanaged[Cdecl]<int,int,int>)fn)(11, 31);
    public delegate void Placeholder(IntPtr a, IntPtr b);
    public delegate bool Compare(IntPtr a, IntPtr b);
    [MonoPInvokeCallback(typeof(Placeholder))]
    public static bool Same(IntPtr a, IntPtr b) => a == b;
    static Delegate keep;
    public static IntPtr Bind() {
        keep = Delegate.CreateDelegate(typeof(Compare), typeof(Call).GetMethod("Same"));
        return Marshal.GetFunctionPointerForDelegate(keep);
    }
    static readonly Placeholder[] callbacks = new Placeholder[1024];
    public static int Total;
    public static IntPtr Capture(int i) {
        Placeholder d = (a, b) => Total += i + (int)a + (int)b;
        callbacks[i] = d;
        IntPtr p = Marshal.GetFunctionPointerForDelegate(d);
        if (p != Marshal.GetFunctionPointerForDelegate(d) ||
            !ReferenceEquals(d, Marshal.GetDelegateForFunctionPointer(p, typeof(Placeholder))))
            return IntPtr.Zero;
        return p;
    }
    public static int Collect() {
        GC.Collect();
        GC.WaitForPendingFinalizers();
        return Total;
    }
}
CS
dotnet "$csc" -nologo -nostdlib -r:mscorlib.dll -unsafe -target:library Call.cs
MONO_PATH="$tmp" "$prefix/bin/mono" -O=gsharedvt --aot=full,asmonly,print-skipped,outfile=Call.s Call.dll
clang -arch arm64 -dynamiclib -undefined dynamic_lookup Call.s -o Call.dll.dylib
cat > probe.c <<'C'
#include <mono/jit/jit.h>
#include <mono/metadata/assembly.h>
#include <pthread.h>
#include <stdio.h>
static int add(int a, int b) { return a + b; }
typedef void (*callback)(intptr_t, intptr_t);
static void *worker(void *context) {
    (*(callback *)context)(13, 7);
    return NULL;
}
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
    method = mono_class_get_method_from_name(klass, "Bind", 0);
    result = mono_runtime_invoke(method, NULL, NULL, &exc);
    if (exc || !result) return 4;
    typedef int (*compare)(void *, void *);
    compare same = *(compare *)mono_object_unbox(result);
    if (!same || !same(fn, fn) || same(fn, NULL)) return 5;
    puts("passed: reflected callback with a void placeholder returned true and false");
    callback entries[1024];
    MonoMethod *collect = mono_class_get_method_from_name(klass, "Collect", 0);
    method = mono_class_get_method_from_name(klass, "Capture", 1);
    int total = 0;
    for (int batch = 0; batch < 6; batch++) {
        for (int i = 0; i < 1024; i++) {
            void *capture_args[] = {&i};
            result = mono_runtime_invoke(method, NULL, capture_args, &exc);
            if (exc) { mono_print_unhandled_exception(exc); return 6; }
            if (!result || !(entries[i] = *(callback *)mono_object_unbox(result))) return 7;
        }
        mono_runtime_invoke(collect, NULL, NULL, &exc);
        if (exc) return 8;
        pthread_t thread;
        if (pthread_create(&thread, NULL, worker, &entries[513]) || pthread_join(thread, NULL)) return 10;
        total += 513 + 13 + 7;
        for (int i = 0; i < 1024; i++) {
            entries[i](11, 31);
            total += i + 42;
            if (i == 0 || i == 1023) {
                result = mono_runtime_invoke(collect, NULL, NULL, &exc);
                if (exc || !result || *(int *)mono_object_unbox(result) != total) return 9;
            }
        }
    }
    puts("passed: live closures, native threads, pointer identity, collection and reuse across 6144 bindings");
}
C
clang -arch arm64 -I"$prefix/include/mono-2.0" probe.c -L"$out/runtime" -lmono-2.0 -Wl,-rpath,"$out/runtime" -o probe
# Hardened runtime, ad-hoc test libraries, no entitlement to allocate executable memory.
cat > entitlements.plist <<'PLIST'
<plist version="1.0"><dict><key>com.apple.security.cs.disable-library-validation</key><true/></dict></plist>
PLIST
codesign -f -s - --options runtime --entitlements entitlements.plist probe
./probe "$tmp" "$tmp/Call.dll"
