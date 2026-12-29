#!/bin/bash
# Run with the Unity Mono compiler prefix and an ARM64 unity_aot.sh output.
set -euo pipefail
. "$(cd "$(dirname "$0")" && pwd)/../ios/sandbox.sh"
prefix=$(cd "$1" && pwd)
out=$(cd "$2" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
sdk=$(dotnet --list-sdks | tail -1)
csc=$(echo "$sdk" | sed -E 's/^([^ ]+) \[(.*)\]$/\2\/\1\/Roslyn\/bincore\/csc.dll/')
cd "$tmp"
export TMPDIR="$tmp/"
cp "$out"/managed/mscorlib.dll{,.dylib} .
cat > Paths.cs <<'CS'
using System;
using System.IO;
public static class Paths {
    public static int Run() {
        if (Environment.OSVersion.Platform != PlatformID.Win32NT) return 1;
        if (Path.DirectorySeparatorChar != '\\' || Path.AltDirectorySeparatorChar != '/' ||
            Path.VolumeSeparatorChar != ':' || Path.PathSeparator != ';') return 2;
        if (Directory.GetCurrentDirectory() != @"C:\Games\One Two\Bin") return 3;
        if (Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData) != @"C:\Games\One Two\Local") return 12;
        if (Path.GetFullPath("C:/folder/../data") != @"C:\data") return 4;
        if (Path.Combine(@"C:\Games", "Bin") != @"C:\Games\Bin") return 5;
        var relative = @"..\Data/é.txt";
        var file = Path.GetFullPath(relative);
        if (file != @"C:\Games\One Two\Data\é.txt") return 6;
        File.WriteAllText(relative, "check");
        if (File.ReadAllText(file) != "check") return 7;
        if (File.ReadAllText("C:/Games/One Two/Data/é.txt") != "check") return 8;
        if (!Path.GetTempPath().StartsWith(@"C:\", StringComparison.Ordinal)) return 9;
        var temp = Path.GetTempFileName();
        using (var stream = File.OpenRead(temp)) return stream.Length == 0 ? 0 : 10;
    }
}
CS
dotnet "$csc" -nologo -nostdlib -r:mscorlib.dll -target:library Paths.cs
MONO_PATH="$tmp" "$prefix/bin/mono" -O=gsharedvt --aot=full,asmonly,print-skipped,outfile=Paths.s Paths.dll
clang -arch arm64 -dynamiclib -undefined dynamic_lookup Paths.s -o Paths.dll.dylib
cat > probe.c <<'C'
#include <mono/jit/jit.h>
#include <mono/metadata/assembly.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <CoreFoundation/CoreFoundation.h>
#include <sys/stat.h>
/* The standalone fixture has no translated engine. Supply only the
 * framework imports that the generated bridge normally routes to w64. */
extern void *mono_dl_fallback_register(void *, void *, void *, void *);
static int random_bytes(void *h, void *p, unsigned n, unsigned flags) { arc4random_buf(p, n); return 0; }
static int thread_mode(unsigned mode, unsigned *old) { if (old) *old = 0; return 1; }
static int host(const char *, char *, int);
static int attributes(const UniChar *name, int level, unsigned *out) {
    int len = 0;
    while (name[len]) ++len;
    CFStringRef s = CFStringCreateWithCharacters(NULL, name, len);
    char path[1024], file[1024];
    int ok = CFStringGetCString(s, path, sizeof path, kCFStringEncodingUTF8);
    CFRelease(s);
    struct stat st;
    if (!ok || !host(path, file, sizeof file) || stat(file, &st)) return 0;
    memset(out, 0, 36);
    out[0] = S_ISDIR(st.st_mode) ? 16 : 128;
    out[8] = (unsigned)st.st_size;
    return 1;
}
static void *load(const char *s, int flags, char **err, void *ctx) {
    return s && (strcasestr(s, "bcrypt.dll") || strcasestr(s, "kernel32.dll")) ? (void *)1 : NULL;
}
static void *symbol(void *h, const char *s, char **err, void *ctx) {
    if (!strcmp(s, "BCryptGenRandom")) return random_bytes;
    if (!strcmp(s, "SetThreadErrorMode")) return thread_mode;
    if (!strcmp(s, "GetFileAttributesExW")) return attributes;
    if (strcmp(s, "BCryptGenRandomW") && strcmp(s, "GetFileAttributesExWW")) fprintf(stderr, "Unhandled framework import %s\n", s);
    return NULL;
}
extern void mono_unity_set_file_hook(int (*)(int, int), int);
extern void mono_unity_set_folder_hook(const char *(*)(int));
static const char *folder(int id) { return id == 28 ? "C:\\Games\\One Two\\Local" : ""; }
extern void mono_unity_set_path_hooks(int (*)(const char *, char *, int), const char *(*)(void));
static int unused(int fd, int close) { return -1; }
static const char *cwd(void) { return "C:\\Games\\One Two\\Bin"; }
static int host(const char *path, char *out, int n) {
    const char *prefix = "C:\\Games\\One Two\\";
    if (!strncmp(path, prefix, strlen(prefix))) path += strlen(prefix);
    else if (!strncmp(path, "C:", 2)) path += 2;
    if (snprintf(out, n, "%s", path) >= n) return 0;
    for (char *p = out; *p; ++p) if (*p == '\\') *p = '/';
    return 1;
}
int main(int argc, char **argv) {
    mono_unity_set_file_hook(unused, 256);
    mono_unity_set_path_hooks(host, cwd);
    mono_unity_set_folder_hook(folder);
    mono_set_assemblies_path(argv[1]);
    mono_jit_set_aot_mode(MONO_AOT_MODE_FULL);
    MonoDomain *d = mono_jit_init_version("paths", "v4.0.30319");
    mono_dl_fallback_register(load, symbol, NULL, NULL);
    MonoAssembly *a = d ? mono_domain_assembly_open(d, argv[2]) : NULL;
    if (!a) return 20;
    MonoClass *klass = mono_class_from_name(mono_assembly_get_image(a), "", "Paths");
    MonoMethod *method = mono_class_get_method_from_name(klass, "Run", 0);
    MonoObject *exc = NULL, *result = mono_runtime_invoke(method, NULL, NULL, &exc);
    if (exc) fprintf(stderr, "Managed error: %s\n", mono_class_get_name(mono_object_get_class(exc)));
    int code = exc || !result ? 21 : *(int *)mono_object_unbox(result);
    if (code) fprintf(stderr, "Windows path check %d failed\n", code);
    else puts("passed: Windows paths, relative file access and temporary files in full AOT");
    return code;
}
C
mkdir Data
clang -arch arm64 -I"$prefix/include/mono-2.0" probe.c -framework CoreFoundation -L"$out/runtime" -lmono-2.0 -Wl,-rpath,"$out/runtime" -o probe
cat > entitlements.plist <<'PLIST'
<plist version="1.0"><dict><key>com.apple.security.cs.disable-library-validation</key><true/></dict></plist>
PLIST
codesign -f -s - --options runtime --entitlements entitlements.plist probe
./probe "$tmp" "$tmp/Paths.dll"
