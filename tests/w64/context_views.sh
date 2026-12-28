#!/bin/bash
# Translate a standalone Windows regression case to a local Apple Silicon app.
set -eu
cd "$(dirname "$0")/../.."
temp="$(mktemp -d)"
trap 'rm -rf "$temp"' EXIT
llvm="${LLVM_BIN:-/opt/homebrew/opt/llvm/bin}"
res=/Applications/DAISY.app/Contents/Resources
export DAISY_SYS="${DAISY_SYS:-$res/kit/sys}" DAISY_OUT="$temp/run" DAISY_HOST=local
clang -Wall -Werror -I w64 tests/w64/audio_stats.c -o "$temp/audio_stats"
"$temp/audio_stats"
mkdir "$temp/in"
for spec in ole32:CoGetContextToken d3d11:D3D11CreateDevice user32:ClipCursor kernel32:ExitProcess; do
    dll=${spec%:*}
    printf 'LIBRARY %s.dll\nEXPORTS\n%s\n' "$dll" "${spec#*:}" > "$temp/$dll.def"
    if [[ "$dll" == user32 ]]; then echo GetClipCursor >> "$temp/$dll.def"; fi
    if [[ "$dll" == kernel32 ]]; then
        printf '%s\n' CreateEventExA OpenEventA DuplicateHandle CloseHandle GetLastError >> "$temp/$dll.def"
        printf '%s\n' CreateThread SuspendThread ResumeThread GetThreadContext Sleep CreateEventW SetEvent ResetEvent CreateSemaphoreW ReleaseSemaphore CreateMutexW ReleaseMutex WaitForSingleObject WaitForMultipleObjects >> "$temp/$dll.def"
    fi
    "$llvm/llvm-dlltool" -m i386:x86-64 -d "$temp/$dll.def" -l "$temp/$dll.lib"
done
"$llvm/clang" -target x86_64-pc-windows-msvc -O1 -ffreestanding -fno-stack-protector -c tests/w64/context_views.c -o "$temp/test.obj"
lld-link /subsystem:console /nodefaultlib /entry:entry /out:"$temp/in/test.exe" "$temp/test.obj" "$temp"/*.lib
name="ContextViews$$"
trap 'rm -rf "$temp" "build/app_$name"' EXIT
"${PYTHON:-$res/py/arm64/bin/python3}" -I -B tools/daisy64.py "$temp/in" test.exe "$name" --arch arm64 --offline --relocate-exe --retina
plist="$DAISY_OUT/$name.app/Contents/Info.plist"
test "$(plutil -extract NSHighResolutionCapable raw -o - "$plist")" = true
test "$(plutil -extract LSEnvironment.W64_RETINA raw -o - "$plist")" = 1
W64_RETINA=1 W64_FREE_MOUSE=1 "$DAISY_OUT/$name.app/Contents/MacOS/$name"
echo "PASS: object waits, cursor clip state, MMX, thread context, COM context and D3D11 typed array views"
