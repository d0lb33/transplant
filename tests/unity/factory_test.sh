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
cd "$tmp"
ln -s "$out"/managed/*.dll{,.dylib} .
cat > Factory.cs <<'CS'
using System;
using System.Linq.Expressions;
public sealed class Factory {
    public readonly int Value;
    public Factory() { Value = 7; }
    public Factory(string s, int n) { Value = s.Length + n; }
    internal Factory(int n) { Value = n; }
    public delegate object Create(object[] args);
    static Create Make(params Type[] types) {
        var args = Expression.Parameter(typeof(object[]));
        var values = new Expression[types.Length];
        for (int i = 0; i < types.Length; ++i)
            values[i] = Expression.Convert(Expression.ArrayIndex(args, Expression.Constant(i)), types[i]);
        var ctor = typeof(Factory).GetConstructor(System.Reflection.BindingFlags.Instance |
            System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.NonPublic, null, types, null);
        return Expression.Lambda<Create>(Expression.New(ctor, values), args).Compile();
    }
    public static int Run() {
        var empty = Make();
        var pair = Make(typeof(string), typeof(int));
        var single = Make(typeof(int));
        GC.Collect();
        GC.WaitForPendingFinalizers();
        if (((Factory)empty(new object[0])).Value != 7) return 1;
        if (((Factory)pair(new object[]{"ab", 40})).Value != 42) return 2;
        if (((Factory)single(new object[]{11})).Value != 11) return 5;
        var args = Expression.Parameter(typeof(object[]));
        var ctor = typeof(Factory).GetConstructor(new[]{typeof(string), typeof(int)});
        var other = Expression.New(ctor,
            Expression.Convert(Expression.ArrayIndex(args, Expression.Constant(1)), typeof(string)),
            Expression.Convert(Expression.ArrayIndex(args, Expression.Constant(0)), typeof(int)));
        try {
            Expression.Lambda<Create>(other, args).Compile();
            return 4;
        } catch (ExecutionEngineException) {}
        try {
            Expression.Lambda<Create>(Expression.ArrayIndex(args, Expression.Constant(0)), args).Compile();
            return 3;
        } catch (ExecutionEngineException) { return 0; }
    }
}
CS
dotnet "$csc" -nologo -nostdlib -r:mscorlib.dll,System.dll,System.Core.dll -target:library Factory.cs
MONO_PATH="$tmp" "$prefix/bin/mono" -O=gsharedvt --aot=full,asmonly,outfile=Factory.s Factory.dll
clang -arch arm64 -dynamiclib -undefined dynamic_lookup Factory.s -o Factory.dll.dylib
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
    MonoDomain *domain = mono_jit_init_version("factory", "v4.0.30319");
    if (!domain) return 10;
    MonoAssembly *a = mono_domain_assembly_open(domain, argv[2]);
    if (!a) return 11;
    MonoClass *klass = mono_class_from_name(mono_assembly_get_image(a), "", "Factory");
    MonoMethod *method = mono_class_get_method_from_name(klass, "Run", 0);
    MonoObject *exc = NULL, *result = mono_runtime_invoke(method, NULL, NULL, &exc);
    if (exc) { mono_print_unhandled_exception(exc); return 12; }
    if (!result || *(int *)mono_object_unbox(result)) return 13;
    puts("passed: full-AOT constructor factories and rejection of unrelated expressions");
}
C
clang -arch arm64 -I"$prefix/include/mono-2.0" probe.c -L"$out/runtime" -lmono-2.0 -Wl,-rpath,"$out/runtime" -o probe
cat > entitlements.plist <<'PLIST'
<plist version="1.0"><dict><key>com.apple.security.cs.disable-library-validation</key><true/></dict></plist>
PLIST
codesign -f -s - --options runtime --entitlements entitlements.plist probe
./probe "$tmp" "$tmp/Factory.dll"
