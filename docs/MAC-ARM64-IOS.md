# Apple silicon and Intel Mac games on iOS

Transplant can package selected Apple silicon and 64-bit Intel Mac games for the iOS library.
The Mac game runs as native arm64 code inside a UIKit host on iOS 18 or later.
Conversion happens on the Mac. The device needs neither a CPU JIT nor a debugger.

## Add a game to the library

Build the desktop app with `app/transplant/build.sh` and keep this checkout
in place. Use **Get Transplant for iPhone and iPad** to build the matching
library app, then sign and install it with the usual provisioning tool.
Add the signing certificate in Transplant on the device.

1. Drop a supported Mac app, extracted game folder or game executable into
   the desktop library. A matching ZIP or DMG also works with Homebrew 7zz.
2. Check the release and limitations on the game page. Select **Build**.
3. Select **Send** and choose the paired device. The single `.transplant`
   package includes the game's assets. The iOS app signs the code on import
   or before play, using the same certificate path as a Windows game.

The equivalent build command for a saved entry is
`tools/port_setup.py build private/games/<title>/work/app --for library`.
The device package is in the title's `packages/` directory. The build log and
symbols by guest UUID stay under `work/app/`. For simulator tests set
`TRANSPLANT_LIBRARY_SDK=iphonesimulator` and use a separate port directory.
A build replaces the previous package with that name. Test with a separate
simulator and only one installed library app handling the reopen URL.

Mac support is experimental and requires a reviewed profile for each release.
Only trusted local profiles listed by name in `private/mac-ios.json` are used.
Keep the JSON array and each `private/games/<name>/work/mac-ios/` directory
private. A clean checkout alone has no game profiles. The builder checks
the executable SHA-256 on intake and at build time, and checks the archive
SHA-256 before extracting into `work/imports/`. It never loads a profile
from the dropped game. The independent fixture in `tests/ios/test_mac_port.py`
shows the format, both SDKs, and failure checks without any game files.

A profile supplies `profile.json` and `host.names`. Apple silicon profiles also
supply `unbound.names` and optionally `redirect.names`. The SDL adapter uses the SDK-specific builds below. A
window adapter supplies trusted `entry.m` and `desktop.m`. Its entry point
`transplant_mac_start` receives a UIView, the resource bundle, the game's
writable root URL and the converted main function. UIKit is already running.
The adapter owns input and rendering. Windows launch options, mods and
display and control settings do not apply.

For an Apple silicon profile with a universal binary, pin the entire executable. The desktop builder uses
`lipo` on a private copy to select arm64. If function names are stripped,
`symbols` may point to a matching DWARF file inside the game. Set
`symbols_sha256` to the digest of that file. The builder checks the digest and
arm64 UUID before reading function names. Include the file in `required` to
catch an incomplete drop during intake. Keep both originals for diagnostics.

Paths in `resources` are relative to the optional `resource_root` (the game
directory by default). For bundled Mac assets, set it to `Contents/Resources`
to put those assets directly in the package. A top-level `Contents` folder
confuses iOS bundle lookup. The builder reserves it and the library's metadata,
code and artwork paths.

For games using SDL3, build static SDL3 for each SDK and provide the
profile's `entry.m`, `SDL3/include/SDL3` and `sdl-<sdk>/libSDL3.a` under
the private work folder. Attach the SDL window to the host scene.

- Use `sdl3-metal` for games that render directly to a Metal layer. Check
  the reported GPU family, drawable size and texture formats. A simulator
  may lack a desktop compression format even when the Mac supports it.
- Use `sdl3-vulkan` for Vulkan games. Enable Vulkan and Metal in SDL3.
  Also provide `VulkanHeaders/vulkan` and `MoltenVK.xcframework` with
  static libraries in `ios-arm64` and `ios-arm64_x86_64-simulator`. Point
  the SDL Vulkan loader to the adapter containing MoltenVK.

Tested with SDL 3.4.2 and, for Vulkan, MoltenVK 1.4.2. Verify the window
size, touch coordinates and Metal features separately.

The package contains unsigned `game.dylib` (adapter) and
`Frameworks/MacGame.dylib` (converted guest). The guest binds host symbols
to its sibling adapter via `@loader_path/../game.dylib`. Mac packages append
`-mac1` to the library ABI so old receivers refuse them before transfer.
Windows package versions stay unchanged. The library signs both files and
keeps writable data separate during package updates.

## Intel Mac profiles

Use `"arch": "x86_64"` for an Intel executable. Existing profiles default to
`arm64`. Give each architecture its own registry key, title and bundle ID so
both versions can coexist. The desktop app compares executable digests when
the two releases have identical filenames. A saved Intel entry has the
architecture `mac-x86_64`. The iOS library receives the usual ARM64 package.

The first build uses Capstone and the Mach-O reader to discover functions
in a position-independent Intel executable with system dependencies.
`tools/mac_intel.py` lifts the code, compiles it with the selected SDK and
links an ARM64 guest. `host.names` maps reviewed Intel function names to
their native replacements, including statically linked library functions.
The compiler caches the translated archive and unwind call sites by input,
translator, SDK and compiler. The import table, dependencies and adapter
are linked again on every build. Symbols in `game.nm` use the source addresses.
To read a guest PC, subtract the runtime image base in `mac_intel.py` and
add the original Mach-O image base.

For a profile using libc++ and Lua, prepare the pinned static libraries
under the same private work directory as the SDL builds. This requires
Apple silicon, Xcode, make, Python 3.11+ with Capstone and network access
on the first run to fetch LLVM and LuaJIT sources.

```sh
python3 -I -B tools/mac_intel_kit.py "private/games/$title/work" --sdk both
```

The C++ library uses Intel string layouts. Lua runs in interpreter mode with
JIT and FFI disabled. The runtime maps the Intel image as writable data
without execute permission. Calls use precompiled ARM64 blocks and callback
slots. The mapping fails cleanly if another allocation occupies its address.

Review every profile's dependencies and calling conventions. This adapter
covers scalar calls and selected C++ stream, callback and format signatures.
Desktop UI APIs, additional Mac libraries, arbitrary C++ aggregates and
dynamically generated code need separate work. Check `library.log` for
unsupported instructions and run with `M64_TRACE=1` for detailed import
diagnostics. An unused desktop backend may have unresolved imports. A path
that calls one will fail. Validate the intended interactive scene on each
target before declaring it supported.

## Standalone development probes

The following sections cover the lower-level converter and an isolated
SDL test app. They are optional when using the desktop library.

## Check the input

Use Apple silicon, Xcode, Python 3.11+, CMake and Ninja. Keep the original app,
working copies, options and outputs in the private port directory. Start with
a sandboxed Mac baseline and a separate test bundle ID. Use only software you
have permission to adapt. A converted game runs with the host app's privileges.

```sh
python3 -I -B tools/mac_arm64.py "$app"
xcrun otool -l "$executable"
xcrun nm -n "$executable"
```

The lower-level converter expects a thin, unencrypted macOS arm64
executable with a named C main and function starts. The SDL2 host also
requires names for the SDL entry points it replaces.
It needs classic dyld rebases and binds, matching file and virtual offsets,
the segment order `__TEXT`, `__DATA_CONST`, `__DATA`, `__LINKEDIT` after
`__PAGEZERO`, and space for branch stubs and their pointers. An empty
`__RESTRICT` marker before `__LINKEDIT` is preserved. Chained fixups,
arm64e, Mac plug-ins and general AppKit code are unsupported. The package
builder includes assets explicitly listed in a profile.

`tools/mac_game.py` keeps the relative layout of executable code, data,
callbacks and compact unwind. It rebuilds the Mach-O load commands for the
target SDK and resolves lazy imports eagerly. dyld runs the constructors and
initializes thread-local storage. Desktop Objective-C class, category and
protocol lists are hidden from registration. Only use this when all those
registrations are unnecessary on iOS. For a recognized LuaJIT build the
converter redirects direct calls to luaL_openlibs through a wrapper that
switches the engine to interpreter mode. Check each game's startup and script
paths separately.

## Build the host

Build SDL2 separately for each SDK. These settings were tested with release
2.32.10. Set `src` to its source directory and `work` to the private work folder.

```sh
for sdk in iphonesimulator iphoneos; do
  cmake -S "$src" -B "$work/sdl-$sdk" -G Ninja -DCMAKE_SYSTEM_NAME=iOS \
    -DCMAKE_OSX_SYSROOT="$(xcrun --sdk "$sdk" --show-sdk-path)" \
    -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=16.0 \
    -DCMAKE_BUILD_TYPE=Release -DSDL_SHARED=OFF -DSDL_STATIC=ON \
    -DSDL_TEST=OFF -DSDL_TESTS=OFF -DSDL_HIDAPI=OFF -DSDL_JOYSTICK=ON -DSDL_HAPTIC=OFF
  cmake --build "$work/sdl-$sdk" -j8
done
```

Prepare a private `port.args` with one argument per line. Include the path
to the Mac app, `--name`, `--bundle-id` and `--host`, each option followed by
its value on the next line. Optional arguments include `--version`, `--icon`,
and one `--arg=value` per game argument. Paths are relative to the checkout
root or absolute. The host sets the working directory to Documents.

The host file lists statically linked functions to redirect. Each line has
one Mach-O name or a pair of names for a replacement. For example,
`_SDL_Init` binds to the host SDL2 implementation and
`_SDL_CreateWindow _tp_window` attaches the SDL window to a UIKit scene.
Verify calling conventions and all crossings between SDL implementations,
including allocation and release. The builder checks that the host exports
each destination. The optional wrappers `_tp_update`, `_tp_poll` and
`_tp_present` count texture changes, finger presses and presented frames.

For functions and data imported from a dynamic library, use `--redirect` with
a file containing three fields per line. Supply the library name as reported
by `llvm-objdump --macho --bind` or `--lazy-bind`, the imported name and
the host export. For example, the standalone test maps
`libSystem _strlen _host_length`. Regular weak imports retain the dyld weak
flag. Each redirect must match an import and cannot also be left unbound.
The lower-level `tools/mac_game.py` command also accepts these files when
building a dylib for a separate host. That host must export the replacements.

Use `--unbound` only for reviewed, unreachable imports. Its file lists one
exact library and symbol pair per line, separated by whitespace. An omitted
import becomes a null pointer. Calling through it will crash. Record why
the path cannot be reached, such as a replaced window backend or an offline
game setting. Look through `conversion.log` before installing. It lists all
redirected functions and omitted imports. A successful link cannot establish
that all reachable paths work.

```sh
python3 -I -B tools/build_mac_ios.py "@$work/port.args" "$work/sim-01" \
  --sdk iphonesimulator --sdl "$work/sdl-iphonesimulator"
xcrun simctl install "$udid" "$work/sim-01/Game.app"
xcrun simctl launch "$udid" "$bundle_id"
python3 -I -B tools/build_mac_ios.py "@$work/port.args" "$work/device-01" \
  --sdk iphoneos --sdl "$work/sdl-iphoneos" --ipa "$work/Game-01.ipa"
```

Use fresh output directories. These commands build directly with clang.
The simulator app is ad hoc signed. The device IPA is unsigned and requires
local provisioning and signing of the embedded library and app. Keep the
matching symbols and original `game.nm` for crash analysis. The converted
library has no source lines.

## Verify execution

Run `tests/ios/mac_arm64/run.sh "$udid"` with a booted arm64 simulator.
The fixture builds both SDK variants and tests constructors, callbacks,
system imports, a redirected function and thread locals on two threads.
For a game, test launch, touch response and changes in game state separately.
With the wrappers above, `Library/MacGame.plist` in the app container records
startup status, build, texture dimensions, counts of touches and frame
presentations, and how many times sampled texture content changed. Compare
two checkpoints from the same run. This detects a stalled launch but cannot
establish that controls work. Test physical gameplay independently.

## Isolated function probes

On `experimental/macos`, `tools/mac_arm64.py` can relink selected functions of a
Mac executable into a small test program. It accepts a trusted, unencrypted thin
arm64 Mach-O or a Mac app containing one. It needs Xcode, and Capstone for assembly
output.

Run from the checkout root. Keep the input, generated assembly, binaries and
inspection results in the ignored private port directory.

```sh
py=/Applications/DAISY.app/Contents/Resources/py/arm64/bin/python3
"$py" -I -B tools/mac_arm64.py "$app"
python3 -B tests/ios/test_mac_arm64.py -v
```

The first command lists function and import counts. Check the code of each
routine and its calling convention before including it. Use the Mach-O spelling
from `nm`, including its leading underscore. For example, a program with the
same symbols as the test fixture can be probed as follows.

```sh
"$py" -I -B tools/mac_arm64.py "$app" --function _draw --zero _pixel \
  --host _emit --host _finish --import _abs --import _optind -o "$work/guest.s"
xcrun --sdk iphonesimulator clang -target arm64-apple-ios18.0-simulator \
  "$work/guest.s" "$work/host.c" -o "$work/probe"
xcrun simctl spawn "$udid" "$work/probe"
```

- `--function` includes a named range from the function starts table. Each
  instruction keeps its offset. Internal branches retain their displacement.
- `--host` redirects direct calls and tail calls to a function the test provides.
  Verify its ABI and behavior. Static linking of a library in the original app
  still allows this when its function names survive.
- `--import` asks the target linker to resolve a system symbol. This covers
  direct calls via stubs and adjacent ADRP and LDR instructions where the load
  overwrites the page register with the imported pointer.
- `--zero` opts in to a **whole zeroed 4 KiB page**. The named global keeps its
  offset within that page. No Mac initial values or pointers are copied. Check
  every access to the page, including unnamed neighbors. The host must prepare
  the state before the call.

The tool rejects indirect branches, undeclared external calls, literal loads and
unknown pages. It cannot check arbitrary pointer arithmetic or infer types,
initializers, unwind tables, callbacks or Objective-C class registration.
Function boundaries must be verified for the specific build. Never supply zero
pages for missing imports. Keep the app sandbox and use a separate test identity.

The independent fixture builds an arm64 Mac program and links selected code
against a second host for macOS, the iOS simulator and iOS devices. It executes
the Mac host. Simulator execution and device play are separate checks.
