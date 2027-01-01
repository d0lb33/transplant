# Porting a Windows game with Transplant

Start with one reproducible scene on the Mac. Follow it through project generation, the simulator, and a signed device build. A game that draws a title screen can still fail on its first 3D scene, save, or audio initialization.

Use [the port record](PORT-RECORD.md) for each game. Keep the completed record, the game and everything built from it in `private/games/<title>`, which Git ignores. [IOS.md](IOS.md) covers the platform runtime, Steam provisioning, input and diagnostics. Check `git rev-parse HEAD` before relying on a particular fix.

## Choose the route

DAISY translates the Windows executable and selected DLLs to native code ahead of time. The host supplies implementations of Windows interfaces. There are three separate questions to answer when a scene fails.

1. Did the translator cover the instructions and all modules that actually execute?
2. Does the runtime implement the Windows behavior they expect?
3. Can this particular host display the output, play audio and deliver input?

| Windows input | Mac test | iOS generator in Transplant | First check |
|---|---|---|---|
| Native x86, PE32 | `tools/build.py` with `--arch arm64` | `--sdk iphoneos`, `iphonesimulator` or `both` | Guest address space, TLS, exceptions, D3D9, library imports |
| Native x86-64, PE32+ | `tools/daisy64.py` with `--arch arm64` | `--sdk iphoneos`, `iphonesimulator` or `both` | 64-bit module list, thunks, graphics backend, address reservation |
| Managed executable, embedded runtime, engine bootstrapper | Identify the actual game binary first | Determine whether that runtime supports an iOS target | Read [Managed](MANAGED.md) and [Unity](UNITY.md) before assuming a native PE route |
| Launcher, installer, updater or service | Find the installed payload | Use its executable and required data | Record launch arguments, working directory, dependencies, accounts and services |

The PE32+ generator rejects `--shader-library` and ignores the PE32 movie and Steam provisioning options. PE32 ignores the PE32+ `--base64`, `--offline` and `--d3d11-shaders` options. `--args=-one,-two` sets the options the program starts with in both. `--device-family universal` means iPhone and iPad. It does not produce a combined device and simulator IPA. A game requiring a Windows driver, unsupported online service or unsupported protection may have no usable route. Keep its requirements in the record.

### Unity Mono on Apple silicon

Drop the complete Windows installation into Transplant. Select the player next to its matching `_Data` directory and build for **This Mac**. Transplant checks that player even when the directory holds several games. For a supported 64-bit MonoBleedingEdge player it prepares Unity Mono, compiles the managed assemblies and embeds the signed libraries in the Catalyst app. IL2CPP stays on the native route.

Unity AOT works with the original files and with named file sets. Choose Steam and native plug-ins as usual. Leave the Mono runtime under automatic control. If a file set explicitly replaces or disables it, remove that choice before building. The native bridge handles Mono requests. Other DLLs still go through the selected providers and their normal compatibility and ownership checks.

The first build needs Xcode, Git and access to the matching Unity Mono source and submodules unless already cached. Branches without pre-generated configure files, including Unity 2022.3, also need autoconf, automake and GNU libtool. Allow several GB for the tools. Progress shows the runtime step and then the assembly count. The Mac runs the AOT compiler at build time. The runtime shipped with the game has neither a JIT nor an interpreter.

The project keeps the images and the method report under `unity64/images`. Check `skipped.txt` if a call fails at runtime. A change to a managed DLL can affect calls in other assemblies, so the builder validates and caches the set together. It checks the Unity version, compiler, SDK, Mono revision, patches and assembly contents before reuse. A developer can still set `DAISY_UNITY_AOT` to a matching, independently prepared image folder. This automatic step applies only to the Mac Catalyst target.

On Unity 2022.3, a dependency injection library can use an expression that takes an `object[]` and constructs an object from its entries in order. Transplant checks the whole method before binding the delegate to the precompiled `ConstructorInfo.Invoke(object[])`. Supply exactly the constructor arguments with their expected types. Reflection can convert arguments differently and wraps constructor exceptions in `TargetInvocationException`. Expressions that reorder arguments, perform other work or capture state still require code that was compiled ahead of time.

## 1. Make an isolated working copy

Use a copy you can run and an installer or installed folder you trust. Leave the original intact. Keep media, game files, generated code, profiles, logs, saves and signing material outside the Git checkout. Avoid a shared bundle ID or a shared DAISY title across unrelated games.

The commands use Bash on an Apple silicon Mac. Run the blocks in one shell. Start in the fork root and change the example values first. Use a **new** `work` directory for every baseline. The installed converter can replace a previous conversion with the same name.

```bash
set -euo pipefail
repo="$(git rev-parse --show-toplevel)"
source_dir="/absolute/path/to/installed/game"
name=ExampleGame
exe=ExampleGame.exe
bid=local.daisy.ExampleGame
work="$HOME/Developer/Ports/$name/run-01"
resources=/Applications/DAISY.app/Contents/Resources
py="$resources/py/arm64/bin/python3"
export PATH="$resources/bin:$PATH"
umask 077
test -d "$source_dir" && test -f "$source_dir/$exe"
mkdir -p "$(dirname "$work")"
mkdir "$work"
mkdir "$work/Logs" "$work/MacApps" "$work/MacData"
ditto "$source_dir" "$work/Game"
game="$work/Game"
cd "$repo"
git rev-parse HEAD
xcode-select -p
xcodebuild -version
xcrun --sdk iphoneos --show-sdk-version
xcrun --sdk iphonesimulator --show-sdk-version
"$py" -I -B -c 'import sys, capstone; print(sys.version, capstone.__version__)'
file "$game/$exe"
shasum -a 256 "$game/$exe"
df -h "$work"
```

Use full Xcode for iOS builds. For Direct3D 9 libraries also check `xcrun --sdk iphoneos --find metal` and `xcrun --sdk iphoneos --find metallib`. Budget for the staging copy, translation intermediates, DerivedData, app, ZIP64 archive, signing copies and installed data. A symlink named `data` in an Xcode project can point to the whole game tree.

### Starting with Setup.exe

The build needs the game as an installed folder. An installer only contains it in packed form. Use the first route that works, then set `source_dir` above to the folder holding the real EXE and run the block above.

| Route | Use it when | Status |
|---|---|---|
| 1. Copy an installed folder | The game is installed on a Windows PC, or a store keeps it in a folder | Preferred. Nothing has to be unpacked |
| 2. Unpack with DAISY | Setup.exe is Inno Setup, an MSI, or an archive DAISY reads | Supported by `tools/intake.py` |
| 3. Run the installer through DAISY | DAISY reports that no reader unpacks it, as with some InstallShield and Wise setups | **Untested here.** Depends on the installer working as a converted program |
| 4. Install with Wine | None of the above gives a complete folder | **Untested here.** Check each step and record what happened |

Keep any parent folders the game's relative paths need. Unpacking or installing does not remove DRM, activation or an online requirement.

**Route 2: DAISY's unpacker.** Keep companion bins and cabinets beside Setup.exe. The installer is read and not run. The conversion UI accepts the same files.

```bash
# Set repo, resources, py and PATH as above.
intake_dir="$(mktemp -d "$HOME/Downloads/daisy-intake.XXXXXXXX")"
"$py" -I -B "$repo/tools/intake.py" "/absolute/path/Setup.exe" \
  "$intake_dir/Extracted" >"$intake_dir/result.json" 2>"$intake_dir/intake.log"
python3 -m json.tool "$intake_dir/result.json"
```

Unpacking can stop when the game's EXE is locked by Steam's DRM (SteamStub). Another route gives the same EXE and does not change that. In Transplant, a 64-bit SteamStub v3 program can be built with the Steam account option: ownership is verified first, then working copies of the executable and any protected DLLs are unpacked in the build folder.

**Route 3: run the installer through DAISY.** If the log says `converting the installer itself`, the chosen program is Setup.exe and not the game. Dropping Setup.exe on DAISY then makes a Mac app of the installer. Run it, choose an install path, and look for the installed game under that app's data folder, which `Contents/Resources/daisy-root` names. If the installer does not start or finish, use route 4.

**Route 4: Wine, only to install.** Wine is not part of the port. The finished Mac, iPhone and iPad apps never use it. Install Wine yourself first, so that `wine` and `wineserver` are on `PATH`.

Wine is not a sandbox. An installer it runs has your account's access to files and the network. Run only installers you trust. Use a new prefix for each game, so everything in it came from this install.

```bash
# Untested. Copies the installer, runs it in an empty prefix and lists what it added.
setup_dir="/absolute/path/to/folder/with/Setup.exe"
prefix_dir="$(mktemp -d "$HOME/Downloads/daisy-wine.XXXXXXXX")"
export WINEPREFIX="$prefix_dir/prefix"
wineboot --init && wineserver -w
ditto "$setup_dir" "$WINEPREFIX/drive_c/setup"
touch "$prefix_dir/before-install"
(cd "$WINEPREFIX/drive_c/setup" && wine Setup.exe) 2>&1 | tee "$prefix_dir/install.log"
wineserver -w
find "$WINEPREFIX/drive_c" -type f -newer "$prefix_dir/before-install" -iname '*.exe' \
  -not -path '*/drive_c/setup/*'
# Installers can keep the original dates, so look here as well.
ls "$WINEPREFIX/drive_c" "$WINEPREFIX/drive_c/Program Files"*
```

Choose a simple install path such as `C:\Games\ExampleGame`. Decline optional extras and starting the game at the end. Then set `source_dir` to the installed folder under `drive_c`, never to the whole prefix.

Check these before relying on the copy:

- **Files outside the game folder.** Look for new files under `drive_c/windows`, `drive_c/ProgramData` and `drive_c/users`. Add a DLL the game needs only when it came from the game or its own redistributable. The other DLLs in `drive_c/windows` are Wine's own and do not belong in the port.
- **Registry values.** Some games read an install path, language or edition from the registry. Compare `system.reg` and `user.reg` in the prefix. DAISY keeps its own registry for each app and does not import Wine's. Note the keys and paths in the port record.
- **Completeness.** Compare the size with what the installer promised. Look for a second archive the game unpacks on first run.
- **Personal data.** Installers can write account names, keys or machine paths into settings files. The game zip includes everything in the folder, so check before sharing it with anyone.

Record the route, installer hash and version in the [port record](PORT-RECORD.md). Continue with step 2: the Mac baseline shows whether the folder is complete. Once it runs, the same folder produces both the [IPA and the game zip](IOS.md#keeping-game-files-out-of-the-app).

## 2. Identify the program and verify the Mac baseline

### Compressed Windows programs and libraries

Transplant's desktop app and `tools/port_setup.py` recognize UPX on x86 and x86-64 and the supported AMD64 WUS0/WUS1 layout by file contents. Scanning, checking a file set and building use temporary copies. A supplied file takes precedence over the game's copy. To use a game's own compressed files, select the game's files and remove any previous manual override for the same path. A scan or build leaves both Original and imported files unchanged.

The build log identifies each unpacked or reused module. The cache key includes the packed bytes, decoder and preparation version. Transplant checks the result's architecture, file type, executable entry point and packing signatures before using it. The normal translation and compilation cache rules still apply. A changed module can also change the addresses of other modules.

UPX requires the separate UPX program bundled with Transplant. WUS uses a static decoder. Neither path executes a Windows program. Protection and ownership checks still apply. Unsupported layouts and invalid output require a compatible file. For a project built with prepared files, use **Build Again** or `tools/rebuild_ios.py <project> build` to recreate the working copy. Direct invocations of `tools/build_ios.py` expect prepared inputs.

### Inspect a working copy

Run intake on the working copy. Folder mode can populate missing DirectX helper DLLs from bundled cabinets. Inspect the candidates, selected EXE, bitness, engine and arguments. A launcher and its game can have different bitness. A 32-bit launcher can run before a 32-bit game: see [Games that start through a launcher](IOS.md#games-that-start-through-a-launcher). Keep the full relative path for a nested EXE. The examples below assume the game root is the EXE directory.

```bash
DAISY_EXE="$exe" "$py" -I -B "$repo/tools/intake.py" \
  "$game" "$work/Intake" >"$work/Logs/intake.json" 2>"$work/Logs/intake.log"
python3 -m json.tool "$work/Logs/intake.json"
find "$game" -type f \( -iname '*.exe' -o -iname '*.dll' \) -exec file {} + \
  >"$work/Logs/modules.txt"
```

### Experimental compatibility mode

In a Mac converter built from this fork, select **Experimental compatibility mode** before converting a Windows game. **Cancel** is the default. **Continue Anyway** applies to this conversion only. Back up your saves first. A build can fail, crash, render incorrectly or damage saves.

For a scripted conversion, prefix the fork's `bash "$resources/convert.sh" "$game"` command below with `DAISY_FFLAG_DEBUG_COMPATIBILITY=1`. This explicitly opts in and prints the warning without prompting. Use the Resources directory of the build containing this change. Omit the flag or set it to `0` for normal behavior.

The converter logs a warning and continues in two cases.

- A DLL beside the EXE uses a known compressor, has the opposite bitness and is absent from the EXE's direct imports. The game may still need a different version of that DLL.
- The HLSL compiler or Direct3D 12 shader converter is missing from the kit. A game that needs it may fail to draw.

The sandbox stays on. Malware scanning, ownership, memory and signing checks still apply. The separate `.arch` diagnostic below works independently. If both flags are set, the converter logs the section-name exception and still checks other signatures. Neither flag changes the game's DRM. The packer scan reports every blocker it finds for the EXE and adjacent DLLs. Review `NOTE` and `BLOCKED` lines in `~/Library/Application Support/DAISY/last-run.log` for the app, or in the captured terminal output for a scripted run.

### Debug a false Denuvo report

Transplant treats a PE section named `.arch` as a sign of Denuvo. If an unprotected build uses that name for ordinary data, compare the two checks below. The debug flag `DAISY_FFLAG_DEBUG_IGNORE_ARCH_NAME` is off by default. Only `1` turns it on, and the inline setting applies to one command.

```bash
DAISY_FFLAG_DEBUG_IGNORE_ARCH_NAME=0 "$py" -I -B "$repo/tools/intake.py" --packer-stop "$game" "$exe"
DAISY_FFLAG_DEBUG_IGNORE_ARCH_NAME=1 "$py" -I -B "$repo/tools/intake.py" --packer-stop "$game" "$exe"
```

Both commands scan the EXE and adjacent DLLs. If the first reports Denuvo and the second prints nothing, the section name alone stopped this scan. Other signatures and checks still apply. An empty result does not guarantee that compilation or launch will succeed.

The flag affects only Transplant's scan. It leaves the game files, licensing requirements and DRM intact. It cannot make encrypted code translatable. An installed converter needs a build that includes this change to recognize the flag.

### Sandboxed conversion

The installed DAISY app and the development checkout have separate code. Drag the folder into DAISY, select the game EXE, keep the sandbox enabled and check the output name. For a separate test location, the installed 1.3 converter also supports the following variables. Confirm the final `DONE` path, sandbox note and `daisy-root` pointer. Keep the first failure log before modifying anything.

```bash
DAISY_ARCH=arm64 DAISY_FULL_ACCESS=0 DAISY_EXE="$exe" DAISY_TITLE="$name" \
DAISY_APPS="$work/MacApps" DAISY_GAMES="$work/MacData" \
  bash "$resources/convert.sh" "$game" 2>&1 | tee "$work/Logs/conversion.log"
app="$work/MacApps/$name.app"
root="$(cat "$app/Contents/Resources/daisy-root")"
codesign --verify --deep --strict "$app"
codesign -d --entitlements - "$app"
printf 'Game root %s\n' "$root"
open "$app"
```

Check `~/Library/Application Support/DAISY/last-build.log`, `~/Library/Logs/DAISY` and the app's game root. Copy relevant logs into this run's directory before another conversion replaces them. Check for `com.apple.security.app-sandbox`, the expected data location and working preference writes. A sandboxed app may still have network access.

### When the Mac needs Transplant's fixes

For a native Windows x64 game on Apple silicon, [save an ARM64 snapshot at conversion time](MAC64-REBUILD.md) to rebuild the sandboxed Mac runtime without translating the game again.

The fork builds both the PE32 Mac executable and the iOS host. Use the installed application's prepared `data` tree as a source for a separate copy. `--auto` can add redistributables to the folder it scans.

```bash
cd "$repo"
ditto "$root/data" "$work/MacInput"
mkdir "$work/MacObjects"
"$py" -I -B -u tools/build.py "$work/MacInput" "$work/MacObjects" \
  "$exe" --auto --arch arm64 2>&1 | tee "$work/Logs/mac-arm64.log"
```

That command builds an executable. A sandbox test still needs the app wrapper. In the reference port we cloned the converter's app, replaced the executable named by `CFBundleExecutable`, signed the shader helper with sandbox inheritance, signed the outer app with the title's original entitlements, then verified both. Use the new title's data path in its sandbox grant. A cloned wrapper still points to the original game root until explicitly changed. Avoid testing saves against your only copy. Use `DAISY_GUI32=0` only to test the classic game window layer when automatic selection chose the full GUI layer incorrectly.

For PE32+ review `tools/daisy64.py` and [the Mac 64-bit notes](MAC64.md). Its argument order differs. Keep the installed sandboxed conversion as the baseline.

**Mac checkpoint** — reach a menu, load into an interactive scene, move the character or camera, play a movie, verify sound with your ears, change a preference, and check a save after a cold relaunch. Record each separately. A static scan warning alone does not prove that the game executes an unsupported block.

### Direct3D 8 on PE32

For games importing `d3d8.dll!Direct3DCreate8`, the PE32 Mac and iOS builders can translate a supplied [d3d8to9](https://github.com/crosire/d3d8to9/releases/tag/v1.17.0) bridge with the program. DAISY supplies the Direct3D 9 device and Metal backend. This route needs a Windows x86 DLL, even for an ARM64 target. Check the release digest before use. The converter checks the DLL interface and leaves a different existing copy alone.

Add `--auto --d3d8to9 /absolute/path/to/d3d8.dll` after the executable in either builder. Use a private staging copy. The option puts the bridge in the game directory before looking for Visual C++ dependencies. Set `DAISY_SYS32` to a directory with the x86 redistributables if your checkout lacks `sys32`. Include these files when preparing external game data. A bridge already present in the game directory can be discovered by `--auto` alone.

To isolate the graphics path, build the SDK-free test on a Mac with LLVM, lld and the installed DAISY kit. Set `bridge` to the downloaded DLL.

```bash
export DAISY_SYS32="$HOME/Library/Application Support/DAISY/kit/sys32"
"$py" -I -B tests/d3d8/staging.py "$bridge"
tests/d3d8/build.sh "$work/D8Test"
"$py" -I -B tools/build.py "$work/D8Test" "$work/D8Objects" triangle.exe \
  --auto --d3d8to9 "$bridge" --arch arm64
```

Use the sandboxed wrapper and shader helper described above with the staged test directory as `data`. A passing run prints `D3D8 light readback and state block OK` and `D3D8 center ff8000 corner 204080`, then exits successfully after presenting. It checks that the bridge can retrieve light properties and restore them through full and partial state blocks. It also checks device creation, a fixed-function triangle and back-buffer readback. Games that assemble shaders with D3DX or use other device features need separate testing.

If video playback works but the first 3D scene fails during shader creation, check whether the bridge loads D3DX dynamically. Stage the matching x86 DirectX redistributables from the game installation in the private copy before conversion. For example, check for both `d3dx9_43.dll` and `D3DCompiler_43.dll` when the bridge requests version 43. Verify the converted module list and test the first 3D scene.

If animated models appear dark while the world renders correctly, check for `SetLight` and `GetLight` in a short `PE2_TRACE_NAT=Light` trace. Some engines read back these lights to build their own vertex shader constants. Compare the diffuse colors and directions with the constants on an affected draw. The light storage test covers this readback path. Full fixed-function light evaluation requires separate testing.

For a PE32 menu that draws but ignores input, use `PE2_INPUTLOG=1` during a short sandboxed test. Check device enumeration, requested data layouts and acquisition. Test a press and release and then a second menu transition. A program can use buffered DirectInput with a preview followed by a one-event read. The two calls must see the same event. Turn off input logging before ordinary play.

### Resize a PE32 Direct3D game on a Mac

The classic Mac window layer lets you resize a titled Direct3D window using the edges or the green button. Set `PE2_WINDOWED=1` at launch to keep a screen-sized popup in a titled window. The Metal layer centers the game image and preserves its aspect ratio. Choose the rendering resolution in the game. Dragging the window changes the size of the displayed image while the guest keeps the same pixel coordinates. Clicks in the unused margins stay outside the game.

Test with `tests/pe32/resize.sh` on an ARM64 Mac with a GUI session. Check a wide window, a tall window, a display-mode reset and clicks near opposite corners.

### Render in Retina pixels on a Mac

For a PE32+ game built with `tools/daisy64.py`, add `--retina` and select the desired resolution in the game. The option enables the Mac app's high-resolution mode and sets `W64_RETINA=1` in its launch environment. When repackaging, preserve both `NSHighResolutionCapable` and the `LSEnvironment` entries before signing. When testing the bare binary, set `W64_RETINA=1` yourself.

A 1920 × 1080 window is then only 960 × 540 points. `--scale 1.5` (`W64_SCALE=1.5`) takes any number from 1 to 2: at 1.5 the same window is 1280 × 720 points, and an 1800 × 1169 screen has room for every size up to 2560 × 1440. For a build with `port_setup.py`, put such options in `mac.args` in the port folder, one word on a line.

On a Mac with a notch the program's screen begins below the menu bar, so a full-screen game keeps its first lines.

The runtime takes its scale from the primary display at launch. On a 2× display a 2560 × 1440 client occupies 1280 × 720 Mac points. On a 1× display it still needs 2560 × 1440 points. Choose a smaller mode if necessary. Relaunch after changing primary displays. The existing single-display model cannot switch scales per window. Disabled by default.

Check the D3D11 log for the requested swap chain, window size in points, backing dimensions and final IOSurface. Compare the same scene at both resolutions. Check menu clicks near opposite edges and after moving the window. Run `tests/w64/retina.sh` for coordinate checks and `tests/w64/context_views.sh` for a translated Windows probe and app metadata checks.

### Check the Mac pointer

Use a local mouse as well as any remote desktop connection. Click one menu item, move to another, then click outside the window and switch back. A remote session can supply absolute positions even while local movement is disconnected. Press Command to release capture. A fresh click in the game can resume capture.

If the game hides or repeatedly recenters the pointer in menus, quit it and try a fresh launch with the Mac window runtime from Transplant.

```bash
open --env W64_FREE_MOUSE=1 "$app"
```

This keeps the Mac pointer visible and connected. The game still receives movement and buttons, and can read back its requested clip rectangle. The host ignores cursor warps and confinement. Check camera movement at screen edges before making this the default for a title. For a persistent setting, put the string `W64_FREE_MOUSE=1` (key and value separately) in the app's `LSEnvironment` dictionary before signing. For one diagnostic run, add `--env PE2_INPUTLOG=1` before the app path and check the runtime log for `detached=0` and matching mouse-down and mouse-up positions.

For a game that should keep the mouse inside its window, use `W64_CONFINE_MOUSE=1` with `W64_FREE_MOUSE=0`. After a click inside the game and a Windows `ClipCursor` request, the runtime checks the content edges at 120 Hz and returns the pointer only when it crosses a boundary. It keeps the mouse connected, ignores guest recentering, and honors cursor hiding during capture. The boundary is the whole client area even if the game asks for a smaller rectangle. This is soft confinement, so a fast movement may briefly cross an edge.

Press Command or switch apps to release. Click in the game to resume. With `PE2_INPUTLOG=1` check that `edges=1` becomes `edges=0` on release and `detached=0` throughout. Free mouse mode takes precedence when both options are set.

### Diagnose intermittent WASAPI sound

Windows takes 10 ms of sound at a time from a program and wakes it after each. An iPhone takes 20 ms or more at once, so the runtime takes the program's sound in even steps and keeps 30 ms ready for the device (`pace` in `w64/game.m`). If the program is still too late, every log says so without an option: `wasapi: the program's sound came too late 12 times, 80 ms missing`, at most every ten seconds.

For a Mac game using the w64 WASAPI output layer, quit the app and launch with `open --env W64_AUDIO_STATS=1 "$app"`. Compare startup against a steady scene. The log records buffer capacity and period in frames, then reports every 100 output callbacks for the first 30 seconds of submitted audio and every 500 callbacks thereafter. An underrun counts a callback where DAISY had to insert silence. The longest callback gap can include a deliberate pause. The guest counters report whole silent writes and adjacent identical non-silent writes of the same length, measured before DAISY applies volume. A repeated checksum can also reflect intentional repetition. Short glitches within a write and repeats that span multiple writes may go undetected. Compare the counters against the time of the symptom. This option logs counts and timing only, never audio, and leaves playback settings unchanged.

### Test quitting a Mac game

In a standalone w64 game, press Command-Q and check that the process exits. Even games without a Windows menu have a Mac application menu. With `PE2_INPUTLOG=1`, look for `Mac Quit requested` to confirm the runtime sent `WM_CLOSE`.

If the game consistently hangs during shutdown, back up saves first. For games without a Windows menu or owner window, set `W64_QUIT_GRACE_MS=5000` to ask AppKit to terminate after five seconds. The optional timeout accepts 1000 to 60000 milliseconds and is disabled by default. It applies only to the Mac Quit command. The red close button still requests a normal window close. Native modal dialogs and sheets can prevent the fallback. Save before quitting because the timeout can interrupt an in-game prompt or save.

## 3. Freeze the module list and capture shaders

Start with automatic discovery on a disposable copy. Compare actual loader messages against the static import list. Libraries loaded by name later, including codecs, audio middleware and older DirectX helpers, can be missed. Use same-architecture redistributables from the title or their supported installer. Recursively check their imports. Keep data files and DLLs together. Decide which modules DAISY provides natively.

For iOS, choose **either** `--auto` **or** an explicit ordered list after the EXE. PE32 automatic discovery replaces the supplied list and handles `steam_api.dll` separately. An explicit list must include all required guest DLLs. Avoid registering two implementations for one DLL. For titles needing Steam, use the supported ownership verification path described in [IOS.md](IOS.md). Keep provisioning files private and use fresh output directories for different titles. A working custom installation is weak evidence for a stock store build.

To compare DLL startup order on an ARM64 Mac, quit the 64-bit game and run `open --env W64_DELAY_LOAD=1 "$app"`. When every slot for a delayed guest DLL points to a translated helper, the loader leaves those slots for the program to resolve. Look for `defers` in the log and compare the DLL's first use with a normal launch. An explicit load or another module's ordinary import can still start the DLL. Host libraries, old address-based descriptors and incomplete helper tables keep the usual binding behavior. Leave `W64_EAGER` unset during this test.

For a 64-bit program that stops while opening a library, `open --env W64_MODULE_LOG=1 "$app"` records failed library and handle lookups, module paths and the size of each PSAPI enumeration. A failed handle lookup before a successful library load is normal. Compare the bytes requested and needed to check for a short buffer. Keep the log private since it can include local paths. Use `W64_EXC=1` to see Windows exceptions in the same launch.

Both levels identify a message box shown on the thread running a process attach callback. The log names the library and distinguishes a TLS callback from DllMain. On ARM64, `W64_MODULE_LOG=2` also reports the first direct access to each system image that Transplant provides and marks accesses on that thread. Looking up a library by name does not count as reading the image. This diagnostic puts each system image in a separate mapping and uses a page fault to record the first access. Use it outside a debugger and compare with a normal launch. Neither setting changes the game's own DLLs.

For a focused WinTrust check, close the app and run `open --env W64_WINTRUST_LOG=1 "$app"`. Search the log for `w64: wintrust` and `first access to system image wintrust.dll`. Registration, import binding, a successful name lookup and a read of the image are separate events. Only a `wintrust call` line shows that Transplant handled a verification API call. It records the policy, action, result and thread's last error. A guest implementation has its own behavior. The first-access diagnostic uses the same page fault mechanism as `W64_MODULE_LOG=2`.

On ARM64, the PE export directory for a Windows system module lists callable functions that Transplant provides. Its size, sections and ordinals can differ from a particular Windows release. `VirtualQuery` reports guest page permissions. Code runs through the ARM64 dispatcher and the host mapping stays nonexecutable.

The host implementations of `WinVerifyTrust` and `WinVerifyTrustEx` recognize the generic v2 file policy, unsigned PE files, missing files and the VERIFY/CLOSE state lifecycle. A successful CLOSE only releases state. Transplant has no Authenticode verifier for signed files. Certificate-bearing images and unsupported policies fail closed. A certificate table or a trusted certificate chain alone cannot prove a file's integrity.

To narrow a startup failure to one DLL, run `open --env W64_ATTACH_LOG=example.dll "$app"` on an ARM64 Mac with the app closed. Use the DLL's filename, including the extension. Search the log for `w64: attach`. The trace follows the thread running that DLL's process attach callbacks, suspending while another DLL initializes. It counts calls completed through the Windows dispatcher, including calls from dependencies on that thread. Inline and fast-path calls can be absent.

Look for changes to the thread's Windows last error, file access and share flags, and requested read sizes. The first 48 details are printed as they occur. At a message box and on return the log summarizes up to 128 distinct functions and shows the last 12 calls in order. For module paths, `full` includes both possible truncations and exact fits including the terminator. The RAX counts describe the integer return register. Ignore them for void functions. Zero or all ones can be valid, and a last error can survive a successful call. Add `--env W64_FTRACE=1` for file paths across all threads and keep those logs private.

For a detailed trace, close the app and set both flags for one launch.

```sh
open --env W64_ATTACH_LOG=example.dll --env W64_ATTACH_DETAIL=1 "$app"
```

Search the app's DAISY Logs for `w64: detail`. Each pair shares a number within that attach. The entry line identifies TLS or DllMain and records the input before the function can change it. An unmatched entry can mean the call is still running. The return line gives raw RAX, the two Windows last-error values and elapsed nanoseconds, including any nested calls. Ignore RAX for void or floating-point results. The existing dispatcher coverage limits still apply.

Common Windows calls have named x64 argument slots in hex, including stack arguments. Use the low 32 bits for a DWORD. Other calls show the first four integer registers without assuming a signature. Depending on the API, outputs include paths, module handles, required and transferred byte counts, file metadata, clocks and fixed-size structures in little-endian hex. The trace escapes control characters and limits paths to 384 code units and handle arrays to 64 entries. Unreadable memory is marked. File payloads, environment blocks, command lines and text conversion buffers are never dumped by this trace.

For a successful `VirtualQuery`, compare `allocation` with the module handle. The `base` and `region` fields describe the page range, `initial` is AllocationProtect and `protection` is the current page mode. The record also includes the state and type.

`GetSystemInfo` and `GetNativeSystemInfo` report the page size and allocation granularity. For `VirtualAlloc` failures, check the protection argument and the runtime's refusal message before diagnosing a shortage of memory. The [ahead-of-time runtime](CODEGEN.md) can return error 8 for a request for writable executable memory outside an image. The runtime limits these warnings to four. The attach summary counts all completed calls even when the detailed trace reaches its limit.

The default is 16,384 pairs. Add `--env W64_ATTACH_LIMIT=500` to change the limit (1–100,000). Counts continue past the limit. A message box or a return reports how many pairs were omitted. Check Previous.log and Older.log too if the log rotated. Keep these logs private because they include paths, addresses and register contents. Detailed tracing changes timing. Leave the diagnostic flags unset for normal play.

### Mac Direct3D 11 geometry and tessellation

Tessellation without a geometry shader needs no conversion ([how it works](IOS.md#direct3d-11-shaders)). A build makes geometry shaders from the game's files ([how it works](IOS.md#geometry-shaders)). If an effect is still absent, look for `geometry or tessellation stages not converted yet` and `.reqx` files under the private `learn` directory. Exercise the affected scene to collect all the variants. The Mac app converter passes a copy of this directory through `--sc` on a subsequent build. For a faster iteration on an existing w64 build, prepare the resources separately.

```bash
"$py" -I -B tools/convert_learned_stages.py "$root/learn" "$work/ConvertedStages"
```

Choose a fresh output directory. The tool uses the installed Mac DAISY kit by default. Supply `--kit` for another kit. It makes a private working copy of the recorded stages and runs the same merge and Metal conversion tools. A failed simple fold can be followed by a successful general merge. Check for the resulting vertex library, JSON and `.pull` layout. A geometry shader warning by itself does not establish that a draw was skipped.

Merge the output into the staged Mac app's `Contents/Resources/sc` before signing, preserving any other converted resources. Keep the files private. Verify the signature and sandbox, relaunch, and check the actual scene for the missing effect. A successful import does not establish that all the draws are correct.

### Direct3D 9 for iOS

On a PE32 Direct3D 9 game, exercise several scenes on the Mac. Look for `*.recipe` files under the converted game's `learn/d3d9`. Include menu, video, shadows, character models, driving and effects. For the one-command workflow in step 4, skip the standalone compilation below. Use it to prepare a library for a single SDK once and reuse it across builds. A Mac Metal library and a simulator Metal library are separate artifacts.

```bash
cd "$repo"
recipes="$root/learn/d3d9"
find "$recipes" -name '*.recipe' | wc -l
mkdir -p "$work/Shaders"
"$py" -I -B -u tools/ios_shaderlib.py "$recipes" "$work/Shaders/shaders.metallib" \
  --min-ios 18.0 --jobs 6 2>&1 | tee "$work/Logs/metal-device.log"
```

Skip this block for other renderers. If no recipes exist, check which backend the title chose and whether the Mac can write to the learning directory. On a missing shader, record its exact name and scene. Recapture, rebuild and replay that scene. The generated PE32 iOS host also tries to translate and compile missing variants on the GPU driver at first use. It keeps their recipes and the pipelines it made, and prepares them in the background on the next launch. Precompile common variants to reduce stutter. A translation or compilation error can still skip a draw.

## 4. Save the per-game options and build

Use Python 3.11+ for the IPA exporter. The generator accepts a trusted `@file` with **one argument per line**. Put the executable first, followed by any explicit DLLs, then flags and values. No shell quotes, comments, blank lines, environment expansion or command substitutions. An argument with spaces belongs on one line. Keep the file private. In this example the shell writes the file, so it resolves variables before the generator reads it.

```bash
cd "$repo"
options="$work/port.args"
printf '%s\n' "$exe" --auto --name "$name" --display-name "Example Game" \
  --bundle-id "$bid" --device-family universal --min-ios 18.0 \
  --app-version 1.0 > "$options"

# Optional for PE32 D3D9 when recipes exist. Use exactly one shader mode.
# printf '%s\n' --shader-recipes "$root/learn/d3d9" >> "$options"
# Optional when the catalog contains a valid AppIcon set.
# printf '%s\n' --asset-catalog "$work/Assets.xcassets" >> "$options"

number=1
out="$work/Build-$number"
ipa="$work/$name-$number.ipa"
"$py" -I -B -u tools/build_ios.py "$game" "$out" "@$options" \
  --build-number "$number" --sdk both --build --ipa "$ipa" \
  2>&1 | tee "$work/Logs/build-$number.log"
```

[games](../games/README.md) holds ready-made options files for games that have run on a device: pass one as `@games/<game>.args`. For a manual DLL set, replace `"$exe" --auto` in the `printf` command with e.g. `"$exe" Audio.dll Video.dll`. Supply a complete list for PE32. Preserve the file alongside the exact fork revision and input hashes. Use a separate file for another edition. Check the module list, lift warnings and any omitted optional libraries in the build log. Reduce `DAISY_JOBS` if the machine is memory constrained.

| Goal | Options after `@port.args` | Result |
|---|---|---|
| Inspect the generated project | `--sdk iphoneos` | Device Xcode project. No signing or Xcode build |
| Fast simulator iteration | `--sdk iphonesimulator --build` | Simulator Release app only |
| Unsigned device export | `--sdk iphoneos --ipa /new/path/Game.ipa` | Device Release app, verified archive, checksum and symbols |
| Small IPA for repeated device installs | `--external-data --game-zip /new/path/Files.zip --ipa /new/path/Game.ipa` | IPA without game files, plus the zip it [plays from or installs](IOS.md#keeping-game-files-out-of-the-app). Later builds omit `--game-zip` |
| The same app on a Mac (new) | `--sdk maccatalyst --build --bundle-id <its own ID>` | [Mac Catalyst app](IOS.md#on-a-mac) in the sandbox, signed for this Mac only |
| Both targets in one run | `--sdk both --build --ipa /new/path/Game.ipa` | Two Release apps and the device archive |

For a **single SDK** the project lives directly in `$out`. For **both SDKs**, PE32 has independent projects at `$out/iphoneos` and `$out/iphonesimulator`. PE32+ has one project at `$out` with SDK-specific guest archives. Each product is at `<project directory>/Derived/Build/Products/Release-<sdk>/<name>.app`. The device and simulator use different Mach-O platforms even on the same ARM64 CPU. Build against the correct SDK. Relabeling device objects can conceal an ABI mismatch, so only `tools/buildcache.py` does it, for translated code, after it has compared all that the compiler gets.

Store data, profiles, generated files and DerivedData separately for each title. After the first build, use [`tools/rebuild_ios.py`](IOS.md#building-a-game-again) on it for runtime changes. A new output directory avoids stale objects, helper credentials and resources. The generator rejects an output directory inside the game and a `data` link pointing at another game. Use `--shader-library /path/to/shaders.metallib` only with its matching single SDK. To rebuild a standalone library for Simulator, pass `--sdk iphonesimulator` to `tools/ios_shaderlib.py`.

### Incremental builds

Build Again checks each 32-bit or 64-bit module before translating it. Unchanged modules can reuse generated source across targets when their addresses and translation options match. With a full cache, a runtime-only edit should give zero modules translated and zero translated C files compiled. Linking, packaging and signing still depend on the selected target. The first check of a part runs the compiler's preprocessor. After that the build remembers which files the part read, their hashes and where the compiler looked for headers, and runs the preprocessor again only when one of those changed.

Look for `@CACHE` in the log or read `build-stats.json` in the output folder. Transplant also records these counts and times under `cache` in `built-<target>.json`. The C counts exclude runtime sources, assembly and link steps. A first build, a deleted entry or a failed checksum can require new translations. Mac and device builds of all games share the cache in `Cache/build` of the Transplant folder. Every build ignores `CPATH`, `LIBRARY_PATH` and the like, which macOS' own `python3` sets for what it starts: with them a compiler also looks in `/usr/local`, and nothing that was kept would fit. `DAISY_BUILD_CACHE=off` disables reuse. `DAISY_BUILD_CACHE_GB` sets the limit in GB. Without it the limit follows the room on the disk.

Nothing leaves the cache by itself. Each build lists the entries it used, and what the translator, compiler, game and settings were, in `Builds/Shared/Pieces` (`tools/pieces.py`). From that:

- `tools/port_setup.py forecast <port folder>` says in a fraction of a second what the next build for each system will find: everything, a part, only the unchanged functions after a new translator, or nothing, with the reason and a time from earlier builds on this Mac. It reads nothing of the game, so it is an estimate. The app shows it by the Build button.
- `tools/port_setup.py cache` says how full the cache is, what each game has in it, and how much is old, which means that no game's last build used it. `--delete old` removes that, and `--delete <port folder>` what only that game uses.
- Before a build that would go over the limit, the app asks whether to raise it or to delete old pieces. A build from a terminal goes over it and says so at the end. With less than 5 GB free on the disk, a build keeps nothing more and says that.

Objects, module images and Unity images are kept with gzip, at about 30% of their size. Reading them back costs seconds in a large build.

### Switching between the Mac and an iPhone or iPad

Build with `tools/port_setup.py build <port folder> --for mac`, `--for iphone` or `--for library`, in any order. Each uses what the others made. Only the runtime, linking, packaging and signing are done for each.

For a Windows game with external files, add `--no-zip` to skip making the zip for this build only.
The saved packaging choice stays in place. This is useful for testing a large game from its folder on the Mac.
File sets with added files still need a zip or a build with the files inside the app.

| Part | Mac Catalyst and iOS |
|---|---|
| Translated C | The same. A 64-bit module's address is in it, so the Mac app has the modules where an iPhone has them |
| Compiled guest code | One object for both. For the two, clang gets the same options but for the system's name and the SDK's folder, and the object differs in the number that names the system |
| Direct3D 9, 11 and 12 shaders | One library, made for iOS |
| Runtime, link, signature | Separate |

A compiled part is taken from another build only if the compiler, its options, the target's version and the whole preprocessed text are the same, wherever the files are. So another checkout or file set can use it too. The Simulator and `--for desktop` have other compiler options and keep their own parts. `c_shared` in the `@CACHE` line counts the parts that came from another system or folder.

A game that is already compiled for the Mac's own addresses, at 1 TB, stays there, so nothing is made again. That needs most of the game to be compiled there: after a large update, or when a build was stopped early, it moves to the iPhone's addresses, as the code has to be compiled in any case. Otherwise it moves to the iPhone's addresses once a finished iPhone or iPad build has left no more to compile there. Modules go from the top of the iPhone's addresses down in their order, so a DLL that is added at the end moves no other. The log says which one it is: `Addresses of the modules`. `--base64 0x10000000000` in a call of `tools/build_ios.py` sets the Mac's own by hand.

A game remembers where its modules are, in `Builds/Shared/modules.json`. A module's address and number are in its code, so without this a DLL more, or a file set that lists the modules in another order, moved most of them and compiled the game again. Now a module keeps its place in every file set and for both systems, and only one that is new or has outgrown its place gets another. If the modules do not fit around the places of other file sets, those give way. Deleting the file costs time only (`tools/module_places.py`, and `--places` of `tools/build_ios.py`).

After a change of the translator, only the functions that changed are compiled. Each function is compiled without knowledge of the others in its file, and its assembler text is kept in the cache (`guest-parts`). The next version of the file is put together from the functions that are there and the few that are not, and does the same as one compiled whole. Now and then two registers of a function are the other way round, as the compiler chooses them by what came before it in the file, so two objects of the same source are not always equal byte for byte. In a module of Satisfactory with 123,000 functions this took a file of 3,800 functions, 52 of them changed, from 27 to 2 seconds of processor time. A change in `runtime/arm64/x86cpu.h` or `pinned.h`, in the compiler or in its options still compiles everything, and so does a game update that moves the functions (`tools/guest_parts.py`). A change of how the file is put together compiles nothing: the text before `JOINS` in `tools/guest_parts.py` is what the kept functions depend on.

`tests/ios/switch.sh` (64-bit, Direct3D 11) and `tests/ios/switch32.sh` (32-bit, Direct3D 9) build a game for one, the other and again, and run the Mac app.

### Use the Transplant app instead

`app/transplant/build.sh` builds `build/Transplant.app`, a window for the steps above. It holds its own copy of the tools and Python ([how it is made](RELEASE.md)), so it can be moved to Applications. Drop the folder of an installed game on it, check what it found, and press Build. **Help > Transplant Guide** explains each step in plain words.

- When this Mac still lacks something, such as Xcode, the app lists it with where to get it, before you add or build a game. **Transplant > Settings > This Mac** shows the list again.
- The folder you drop is only read. Transplant works with a copy in its own folder. On the same APFS disk the copy is there at once and takes no space of its own. From another disk, a game of up to 1 GB is copied, and a larger one is used where it is until you move it.
- Everything is in one folder, `~/Transplant` unless you choose another place under **Settings > Storage**: `Games/<title>/Original` (the game and its zips), `Games/<title>/Settings`, `Games/<title>/Builds/<platform>`, one `Cache` for all games, and `Logs`. `tools/places.py` is the only code that knows these places. Moving the folder keeps the builds, and nothing has to be compiled again.
- **Builds** in the sidebar is the queue. While a game is built, Build on another one adds it, and **Add Builds** takes many games at once, for the Mac and for iPhone and iPad. They are built one after another, because each build uses the whole Mac. What has to be asked, such as about the cache, is asked when a game is added, so that nobody is needed later. The Mac stays awake until the queue is done, a build that fails or is stopped does not hold up the next one, and the page says how each one went. A build from a terminal is waited for too. Quitting the app empties the queue. `tests/ios/queue.sh` checks the order with made-up games.
- **Storage** in the sidebar shows what all of it takes, as a ring: game files, zips, Mac builds, iPhone and iPad builds, the build cache and the rest. Each game opens to its own parts, and **Show** opens each in Finder. The same list is at the end of a game's settings. Files that macOS shares between copies count once. In a terminal: `tools/port_setup.py storage` (`tools/storage.py`).
- The cache has a limit, which **Storage** shows and changes. Nothing in it is deleted unless you choose it: Transplant asks before a build would go over the limit.
- **Files the game lacks** lists libraries that the game expects Windows to have. Microsoft's C++ and DirectX files come from the installer that most games have in a `Redist` folder. What is not there, the next build downloads from Microsoft, checks against a fixed SHA-256 and keeps in the Transplant folder's cache for other games. They go in the app, not in the game folder or the zip. On a Mac without internet, **Add File…** takes them out of an installer that you choose. Visual C++ 2002 and 2003 (`msvcp70.dll`, `msvcp71.dll`) have no such download, so you add those yourself. The section also names files that should be in the game folder, and parts of Windows that Transplant does not have. None of this stops a build.
- **Find out why** appears when a game that you opened from the app has closed. **Check last run** does the same later. It reads the game's log and says in plain words what happened and what to try, with the game's own error message if it left one. macOS can ask first, because the log belongs to another app. In a terminal: `tools/port_setup.py why <port folder>`.
- [Configuration and history](#configuration-and-history) are in the game's `Settings` folder.
- **Move Game Files** in the game's menu, or **Location** in its settings, moves the game folder and its zips to another folder or a drive. **Settings > Storage** does it for the whole Transplant folder. [Moving a game's files](#move-a-games-files).
- **Keep Only the Zip** moves the unzipped folder to the Trash when the compressed zip has every file. [Keep only the compressed zip](#keep-only-the-compressed-zip).
- Files are in groups. Every file starts switched on, because a game can need any of them to start. The app warns when a file is off and another one needs it. Settings tested in `games/` leave out the browser and tool files they were tested without. When Transplant has its own version of a library and uses that first, the file says that too.
- **Starts with** picks a program that runs before the game, for a game that starts through a launcher, and **Then runs** is the game. The app offers a program whose name says it is a launcher, and fills in the game from the names it finds inside that program. Nothing changes until you choose. The launcher has files of its own to translate. Those that only lie beside it and belong to the game start switched off, as they would be translated twice. The game gets the launch options its launcher gives it, then yours.
- **Skip the launcher** starts the game directly, with only your launch options. Use it when the launcher draws nothing, waits for the game or needs a web page. A .NET launcher, a 64-bit one, or a launcher of a 64-bit game cannot run, and the app says so. [What a launcher can do](IOS.md#games-that-start-through-a-launcher).
- **How the app gets the game** decides where the game's files come from: a compressed zip in the [DAISYZ format](IOS.md#compression), a plain zip, no new zip, or all of them inside the app. A zip is made once and used again until the game folder changes. Then a new one takes the files that are still the same [from the last one](IOS.md#compression), so only what changed is compressed.
- A build that a terminal or an agent starts with `tools/port_setup.py build <Settings folder> --for mac` (or `library`, or `iphone` for a separate app) shows in the app too, with its progress, log and result, also after you quit the app and open it again. **Stop** asks first. `TRANSPLANT_HOME` names another Transplant folder for the tools. The app reads `progress.json` in the game's settings folder. `tools/build_ios.py` and `tools/rebuild_ios.py` do not write it, so a build made with those alone does not show.
- A step that can be counted has its own bar under that of the build, with the time that is left: checking saved parts, translating, compiling, preparing shaders, converting videos, unzipping, and writing the zip. The time comes from the last minute, so it changes when a build goes from parts it can reuse to parts it has to compile. Steps such as linking have no count, so they show no time.
- Compressing and checking a large game can take many minutes. A second bar under the first shows how much of the game is done and about how long is left.
- **Launch options** can be changed later in the built app too: the gear on its launch screen has them. The app names those that an Unreal Engine game's starter always adds in front; you do not have to write them. See [launch options](IOS.md#launch-options).
- **Export** saves one zip with the settings now and those the last build used, the build logs, the Mac app's own logs and crash reports, the hashes of the translated files and a summary. It has no game files, saves or Steam sign-in. It takes out your name, home folder, email and Steam IDs where it recognizes them, so read it before you share it. `tools/port_setup.py export <port folder> <new.zip>` does the same.
- A game's app is named after its title and its program, such as `GIANTSEngineFarmingSimulator2019Game`, or only the title when both say the same. Its bundle ID, saves, zips and IPAs go by that name. Two games that call themselves the same are therefore apart on a device and on the Mac. Two games with the same title and the same program name still share a name, so change `title` in the `port.json` of one before you build it.
- The Mac app shows the name you gave the game in Transplant, or its title, in the Dock, Finder and its menu, and the icon of the game's program. A program without one gets the middle of its cover. After you rename a game, the next build has the new name. Saves stay where they are (`mac_looks`, `tools/build_ios.py`).
- Removing a game takes it off the list and keeps its folder in `Games`, or moves that folder to the Trash if you choose so: the copy, settings, zips and builds. The folder you once dropped, and the saves, stay either way.
- How many files a build works on at once depends on the memory that is free when each part starts. Translating allows 8 GB for each module. Compiling allows 1 GB for each file and leaves two cores for the rest of the Mac. `DAISY_TRANSLATE_JOBS` and `DAISY_COMPILE_JOBS` set one part by hand, and `DAISY_JOBS` sets both. The one for a part goes first. Empty or 0 means automatic. A number that memory may not have room for gives a warning. The `@JOBS` lines in the log and `workers` in `built-mac.json`, `built-library.json` or `built-iphone.json` say what a build used and why. None of this changes what a build makes, so the cache still counts. `DAISY_LIFT_JOBS` is something else: the processes inside the translation of one large module.
- A file of translated code is compiled a slice at a time, about a quarter of a usual file, and then put together from its functions (`tools/guest_slices.py`). Compiling one whole takes up to 2.8 GB, and 6 GB for the largest of Satisfactory, so a Mac with 8 or 16 GB compiled one to three at once while most of its cores waited. With slices a compiler and its Python peaked at 0.93 GB. Over 40 files of Satisfactory on an M5 Max, slices took 2.4% more processor time and the same time in all. 240 of 136,000 functions differed, nearly all in which registers they use or by a few instructions, as after a change of the translator. One used a copy of a helper instead of calling it. All code together was 0.2% smaller. How fast a game runs with it has not been measured. `DAISY_COMPILE_SLICES=0` compiles every file whole and allows 2.5 GB for each. So does a build without the cache, which slices need. Large files that cannot be cut go one at a time.
- For a 32-bit Direct3D 9 game, the first build takes the shaders out of the game's files and puts them in the app ready to use. A game with thousands of them takes about a minute longer that once. The Mac app also records what a game loads while you play, for shaders the files do not show, and the next build has those too. They are kept in `shaders` in the port folder. [What it finds](IOS.md#bundling-direct3d-9-shaders-for-pe32-on-device-and-simulator).
- For a 64-bit Direct3D 11 game, Unity's included, the first build does the same. A game with thousands of shaders takes several minutes longer that once. The app makes a shader the files do not show while the game runs, which can pause it the first time. [What it finds](IOS.md#direct3d-11-shaders).
- Later builds do not search again while the game's files stay the same, with a file set too. File sets of one game share the Direct3D 12 shaders of the same archives, so another DLL does not start that search. The shorter search for Direct3D 11 shaders runs again when a file set changes.
- For a 64-bit Direct3D 12 game, the first build looks for every DXIL shader in those same files and in the archives of Unreal Engine 5, and prepares each so that it fits any root signature. That can add some hundred megabytes to the app. [What it finds](IOS.md#direct3d-12-shaders).
- **Precompiled shaders** is on. Turning it off leaves the shaders out of the next build. Direct3D 12 needs them to draw on iOS. On a Mac the app then converts most of them as it runs. The prepared ones stay in the port folder, so turning it on again does not make them again.
- **This Mac**, **iPhone and iPad** and **Separate App** choose what is built. iPhone and iPad makes a `.transplant` file for [the Transplant app of many games](IOS.md#many-games-in-one-app), in `Builds/iOS/` of the same title, and a new build replaces it. **Send** then sends it with its zip [over the air to a paired device](IOS.md#sending-games-from-the-mac), or shares it with AirDrop. Separate App makes an IPA of only this game. The Transplant app takes 64-bit games, games with a 32-bit launcher, and the same Steam settings as a separate app. This Mac makes a Mac Catalyst app of a 32-bit or 64-bit game.
- **Devices**, at the bottom of the sidebar, lists the paired iPhones and iPads. A device's page sends it games and new versions of Transplant, and shows [its log while you play](IOS.md#sending-games-from-the-mac).
- The d3d8to9 bridge still needs the commands in this guide.

#### Configuration and history

Transplant uses configuration schema 3 and reads no other: add a game again that an earlier version set up. The desktop release identifies the UI, the schema describes saved settings, and the runtime ABI identifies which game packages work with a library app. Changing settings formats alone does not require rebuilding installed games.

- `port.json` holds the original program, architecture, Steam mode, module order, shared build settings and active file set. `Original` uses the automatic build. For another set, its program, Steam and library choices take precedence.
- `variants64.json` holds the named sets when present. Both JSON files carry `schemaVersion`. `modules.args` and `options.args` are generated for the original settings. Use `port_setup.py build` to apply the active set. `scan.json` caches the last scan for the app.
- Each save backs up the files in `history/` and regenerates the arguments, so do not edit those by hand. Existing library order is preserved. Transplant restores the prior files on a write failure, or on the next open after an interruption. Unknown JSON settings survive ordinary edits.
- **Advanced → Configuration → Restore…** selects an earlier snapshot by date. The current settings stay in history. Restoring keeps the current game folder location and leaves saves, builds and supplied copies alone.
- For a support report use **Export Settings and Logs…**.

Run `tools/port_setup.py configuration <port folder>` to list snapshots, and add `--restore <snapshot ID>` to restore one. Keep the entire port and history private.

#### Choose the libraries of a 64-bit game

Most games need no choice here. Transplant finds the libraries when you add the game, and includes what it needs.

- **Settings → Games to Include** is there for a collection, such as several games behind one menu. Switch off the ones you do not want. The app gets smaller and the build shorter. The games' files stay in your folder.
- **Switched off** appears when you left out a library that another one asks for. **Include It** brings it back.
- **Missing** names a library that is nowhere in the folder. Transplant gets almost all of Microsoft's by itself. For the rest, choose **Add File…** and give it the file or its installer.

**Advanced → Libraries** lists everything that is included or left out, with the reasons and an estimate of the size. After the game's folder changes, choose **Look Again**. See [how they are found](IOS.md#libraries-of-a-64-bit-game).

#### Choose Steam and add files

**Settings → Steam** has the same three choices for every game. See [what answers the game's Steam calls](#what-each-steam-choice-does).

- **Transplant's Steam**: Steam on this Mac confirms that you own the game during the build.
- **No Steam**: Transplant answers the calls without an account.
- **The game's own files**: the game uses the Steam files that came with it.

For a 64-bit game, the third choice is kept in a file set named Custom. The app shows only the choice, and choosing it again uses the same set and its builds. **Advanced → Steam files** has two choices that few games need: leaving the Steam files of a 64-bit game out completely, and the Mac client bridge.

**Settings → Added Files** puts mods and replaced files on top of a 32-bit or 64-bit game. The game folder stays as it is.

1. Choose **Add Files…**, then drop files or a folder, or choose them. Transplant proposes a place: the file of the same name in the game, next to the program, or the top of the game folder. A folder's contents go to the place you pick. Only add files that you trust and have the right to run.
2. The first file makes a set. With more than one set, **Build with** picks the one to build, or only the game's files. The menu beside it makes, renames, duplicates and deletes sets. A set has its own Steam choice.
3. **Automatic** uses a library when the game asks for it. A library that a 64-bit game does not load by itself says so. Choose **Use It** for a plug-in that is loaded by name or for an eligible Windows proxy. **Use Transplant's** takes Transplant's version of a Windows library, **Keep as data** leaves the file without using its code, and **Leave out** blocks that name. In a 32-bit game an added library is on unless you choose **Keep as data**. The game's own 32-bit libraries are switched on and off under **Advanced → Files to Translate**.
4. **What Gets Built** lists the libraries and why each is there. A name found in a string is only a suggestion. The list cannot predict every runtime load or guarantee that a Windows function is implemented. A set of a 64-bit game has every library that a build of only the game's files has. If one of those asks for a library that is not there, it stays in and the list names what is missing: often that is for another graphics card, or loaded only when it is called. A file that you add or choose yourself has to be complete. A 32-bit build finds a library by its file name, at most two folders deep, and an added library that it would not find is named with the reason.
5. Build in the usual way. For added files choose **Inside the app** or make a zip and use the matching zip with the build. Each set has separate build output. The game's identity and save location stay the same. Installing a different build of the same game can replace the installed one. Use a separate test port with a distinct app identity for isolated testing.

A new name for a set changes only what the app shows, so its builds and zip stay with it. Deleting a set keeps its private copies, builds and zips on the disk. **Advanced → Configuration → Restore…** brings it back.

The port keeps `variants64.json` and private copies in `supplied64/`. Moving or deleting the source of an import has no effect. To update a file, import it again at the same destination. A missing or damaged managed copy blocks the build. While the game's drive is away you can edit the set using the last list of files. Reconnect to check it. For a zip-only game, checking and building temporarily extract the kept zip. A build overlays a temporary clone or copy, so allow space for it and for any new zip. A set keeps its zip until the game or its imported files change. The original folder and kept zip stay unchanged.

The same editor operations are available from the checkout. Each command reads one JSON request on standard input. For example, with `port` set to the private port folder and `py` set to the Python interpreter above, run the following commands.

```bash
printf '%s\n' '{"op":"new","value":"Test"}' | "$py" -I -B tools/port_setup.py variant "$port"
printf '%s\n' '{"op":"import","value":"/path/to/overlay"}' | "$py" -I -B tools/port_setup.py variant "$port"
printf '%s\n' '{"op":"exe","value":"Bin/Game.exe"}' | "$py" -I -B tools/port_setup.py variant "$port"
printf '%s\n' '{"op":"provider","path":"Bin/plug.dll","value":"guest"}' | "$py" -I -B tools/port_setup.py variant "$port"
printf '%s\n' '{"op":"check"}' | "$py" -I -B tools/port_setup.py variant "$port"
"$py" -I -B tools/port_setup.py build "$port" --for mac
printf '%s\n' '{"op":"use","value":""}' | "$py" -I -B tools/port_setup.py variant "$port"
```

Check the returned `problem` and `plan` after each edit. The build checks again. For a Mac Catalyst run of a 64-bit game use **What Gets Built → Show Which Files It Loaded** to compare the last run with the build. On a phone or tablet check the game's own log for `w64: provider` and `w64: missing`. Keep the logs and manifests private.

#### Move a game's files

A game's folder and the zips made from it can be on an external drive. The port folder with settings and builds stays where it is, and so do saves: they are in the Mac app's container, or beside an older 64-bit desktop build, which is never moved or deleted.

1. The files are copied into a folder of the game's own at the new place, read back from the disk and compared by SHA-256.
2. Every record then names the new place: `port.json`, `scan.json`, `zip.json`, the shader notes, the last builds and `mac.args`.
3. Only then are the old files removed, and only those that were copied and have not changed since.

`moving.json` in the port folder says how far that is. If the Mac stops or a drive is pulled out before step 2, the original is still in use and the copy is taken away. After it, the copy is in use and the rest of the original goes when its drive is there. Free space is checked first, and **Cancel** works until step 2. `files.json` remembers the drive by its volume ID and where the files were first, for **Move Game Files Back**.

While the drive is away the game shows **Not connected** and names it. It can still be opened, renamed and set up. Building and sending wait for the drive. A move does not make the zip, the shaders or the translated code again: dates are kept, and where a drive keeps them less exactly the records are updated.

A Mac game that plays from its zip can ask once for the zip after a move, because it holds its own permission for the file.

In a terminal: `tools/port_setup.py move <port folder> --to <folder>`, or `--back`. `tools/port_setup.py settle <port folder>` finishes one that was cut off. `tests/ios/test_game_place.py` checks this with disk images.

#### Keep only the compressed zip

**Keep Only the Zip**, in the game's menu and under **Location** in its settings, removes the unzipped game folder when the game has a compressed zip. It is your choice for each game, and Transplant never does it by itself.

1. Right before the folder goes, every file in it is read and compared with the zip by SHA-256, in both directions. The compressed blocks are really unpacked for that. If a file is missing or different, the folder stays and the app names it. The folder also stays if another game uses it, if it holds a build, or if a built Mac app reads the game from it.
2. The folder moves to the Trash. Nothing is deleted. The space is free once you empty the Trash. Until then you can also put the folder back from there.
3. `kept.json` in the port folder lists each file with its size, exact date and SHA-256.

When a build, a new look at the game or **Add File** needs the folder, the game is unzipped to `unzipped/` in the port folder and removed afterward, also after an error or **Stop**. What a crash leaves goes at the next start. Free space is checked first: it needs as much as the whole game. The files get their exact dates back, so the zip, the prepared shaders and the translated code are not made again.

**Restore Game Folder** unzips the whole folder to where it was, reads it back and compares it. The zip stays.

The Mac app you built does not need the folder. An app with the game inside has a copy of its own, and so does an older 64-bit desktop build. Any other gets the files from the zip the first time you open it, or plays from the zip, so keep the zip. Transplant has no other copy of the game after this, so keep a backup of it. A file that a game or a mod wrote into the game folder is not in the zip, so the folder is not removed while there is one. Saves of a built app are in its container and are not touched.

`tools/rebuild_ios.py` and an Xcode project opened by hand read the game folder themselves. Restore it before you use those. In a terminal: `tools/port_setup.py keep-zip <port folder>` and `tools/port_setup.py restore <port folder>`. `tests/ios/test_game_kept.py` checks this.

##### What each Steam choice does

The **Steam** choice controls how the game connects to Steam. The direct `tools/build_ios.py --steam game` flag remains specific to 32-bit programs.

| Choice | What answers the game's Steam calls |
|---|---|
| No Steam | Transplant answers without an account. The command line calls it `none` |
| Transplant's Steam | Transplant's Steam support, after Steam on this Mac confirms ownership. This runs before translation, so Steam must be open and signed in when the build starts. Available for 32-bit and 64-bit games |
| The game’s own files | The game’s `steam_api.dll` for 32-bit programs or `steam_api64.dll` through a 64-bit file set. Valve’s original expects a Steam client, which iOS lacks. |

A 64-bit game protected with SteamStub v3 needs **Transplant's Steam**. Transplant verifies ownership with Steam first, then unpacks working copies of the executable and any protected DLLs under the build output; the game folder is not changed.

## 5. Run an isolated simulator test

Pick a compatible booted or shutdown simulator. A temporary simulator and an unused bundle ID protect existing saves. Installing over the same ID updates that app. Confirm the target before starting. For the combined command above, use the following paths.

```bash
sim="$out"
device="$out"
if test -d "$out/iphonesimulator/$name.xcodeproj"; then
  sim="$out/iphonesimulator"
  device="$out/iphoneos"
fi
simapp="$sim/Derived/Build/Products/Release-iphonesimulator/$name.app"
devapp="$device/Derived/Build/Products/Release-iphoneos/$name.app"
xcrun vtool -show-build "$simapp/$name"
xcrun vtool -show-build "$devapp/$name"
xcrun simctl list devices available
```

Expect `IOSSIMULATOR` and `IOS` respectively. Use the simulator app directly.

```bash
sid="replace-with-simulator-UDID"
xcrun simctl bootstatus "$sid" -b
open -a Simulator
xcrun simctl install "$sid" "$simapp"
xcrun simctl launch "$sid" "$bid"
container="$(xcrun simctl get_app_container "$sid" "$bid" data)"
logs="$container/Documents/DAISY Logs"
tail -n 60 "$logs/Current.log"
xcrun simctl io "$sid" screenshot "$work/Logs/sim-$number.png"
```

Read boot status text even on a zero exit code. Record migration warnings. On multi-display devices select the active display when capturing a screenshot. An inactive display can return an entirely black image. Wait for first-run file seeding before treating a slow start as a hang. The host creates a writable data tree under Application Support. Modified files can survive an update. Test a clean install and an upgrade separately.

### Confirm the game receives input

For an XInput title, exercise the first controller read, D-pad, A/Back, both sticks, both triggers and a held stick plus a simultaneous button. Verify the action in the game. Tap the gear and enable **Input log** briefly. Look for player-one reads and a packet change while touching a button. A UI highlight proves only that UIKit saw the touch. A stationary read count suggests a different input API or a stalled guest. Prompts can depend on the most recent input.

Check taps on empty canvas, hidden controls, auto-hide after ten seconds, the first waking tap, stick cancellation after backgrounding and external controller takeover. Hiding the overlay preserves the player-one connection. Touches between controls reach pointer input. See [controller behavior](IOS.md#touch-controller). Turn tracing off before measuring performance.

## 6. Verify, sign and test on a device

```bash
(cd "$work" && shasum -a 256 -c "$name-$number.ipa.sha256")
cat "$ipa.symbols/UUID.txt"
xcrun dwarfdump --uuid "$ipa.symbols/$name.app.dSYM"
plutil -p "$devapp/Info.plist"
```

`--ipa` uses the Release device build with signing disabled. The exporter checks the platform, executable permissions, absence of a signature, data paths and sizes, ZIP contents, executable mode and CRCs. It supports ZIP64, stores large assets without recompressing them and refuses symlinks or existing output names. Use a local filesystem that supports hard links, such as APFS. The checksum identifies the exact unsigned archive. Compare input file hashes separately for bitwise provenance.

For an existing unsigned build, run `"$py" -I -B tools/package_ios.py "$devapp" "$game" "$work/another-build.ipa" --symbols`. The sibling `.app.dSYM` must match the executable UUID. Keep the `.ipa.symbols` folder private. The executable and debug data stay outside the IPA.

Sign a copy using your own provisioning and a signer that handles the archive size. Alternatively, open the device Xcode project, select the intended team, identifier and physical destination, then build and run. Record the actual installed bundle ID, version, build, model, OS and image UUID. A new Xcode build can have a different UUID, so retain its symbols too. A simulator launch, a Mac running an iPad app and a successful CRC check each leave physical-device behavior unverified.

Use the same scene and settings on both platforms. Capture a cold start, menu, movie, first real 3D scene, busy scene, save and reload, background and resume, audio route change and a sustained run. Check storage, memory and thermal state. Change one graphics setting or code revision at a time. Record frame times after the first shader pass as well as cold-start stalls.

## 7. Triage from evidence

| Observation | First discriminating check | Where to look |
|---|---|---|
| Launch ends before the menu | Confirm executable, working directory, bitness, dynamic imports and guest exit code | Intake, generated manifest, loader and `ios/AppHost*.m` |
| Missing preferences or save warning | Verify the sandbox path and actual file creation | PE32 directory creation, guest Documents, `ios/seed_data.m` |
| Sound starts but video stays black | Check active display, window size, draw counts, shader names and decoding activity | `ios/user32_uikit.m`, `runtime/d3d9_draw.m`, movie backend |
| Pink overlays or stretched geometry | Compare screen-space POSITIONT draws, texture formats, vertex uploads and base indices | `runtime/d3d9_device.m`, `runtime/bc_upload.h`, `runtime/d3d9_draw.m` |
| First large scene crashes | Symbolicate first. Check transient allocation and encoder lifetime across a ring spill | Metal backtrace, draw sizes, memory and exception logs |
| Mixer initializes but audio is silent | Check available devices, selected sample format, first non-silent mix and actual output | `runtime/dsound.c` and host audio session |
| Frame rate collapses | Separate shader compilation from drawable waits, CPU work and thermal limits | Profile the same Release scene on hardware and simulator |
| Keyboard prompts persist | Check the game's XInput reads, ordinals, controller packet changes and last input | `ios/TouchController.m` and the guest input backend |
| Device disappears without a final log | Check OS crash or memory termination reports and remaining storage | Device diagnostics, matching dSYM and last heartbeat |

PE32 projects compile the D3D9 shader translators into the iOS runtime. Unsupported BC1/2/3 textures are unpacked to RGBA8 when the GPU lacks BC support. This increases memory use. Explicit buffer uploads and index rebasing also cost CPU time. The fixed-function and programmable shader paths cache successful fallback functions. These fixes address specific failure modes. They do not guarantee compatibility with another engine or graphics API.

### Collect a crash report

Before repeated retries, share through the gear menu or copy **DAISY Logs** from the app in Files. Save `Current.log` immediately, `Previous.log` after a restart, and `Older.log` if present. The host periodically rotates large logs. Include the exact scene, last action, time, build number, model, OS, display mode, input source and any `.ips` report. Remove personal paths and credentials before sharing. On Simulator, `ditto "$logs" "$work/Logs/session-$number"` preserves the current set.

Match the binary image UUID from the report to the saved dSYM. For an address in the app image only, use the actual image load address and absolute program counter from the same run. For an image-relative offset, add that offset to the load address first.

```bash
dwarf="$ipa.symbols/$name.app.dSYM/Contents/Resources/DWARF/$name"
xcrun dwarfdump --uuid "$dwarf"
# Substitute real hexadecimal addresses from the report.
xcrun atos -arch arm64 -o "$dwarf" -l "$image_load_address" "$absolute_pc"
```

A guest Windows address has a different address space. Use the translated module map and guest trace for that address. Keep the first reliable reproducer and retest it after each fix.

## Regression checks

Run from the fork root. The SDK test uses the bundled PE fixtures, creates a temporary tree and removes it on exit. It builds four products and verifies both unsigned exports. The 64-bit probe expects a special host import for its arithmetic test. Use `tests/ipados64/demo/data/counter64.exe` as the standalone GUI smoke test.

```bash
python3 -B -m unittest discover -s tests/ios -v
PYTHON="$py" tests/ios/ports.sh
PYTHON="$py" tests/ios/launcher.sh catalyst   # or the UDID of a booted simulator
tests/ios/touch_ui.sh "$sid"  # booted ARM64 simulator
# Mac regressions need clang, lld-link and llvm-dlltool on PATH.
export PYTHON="$py"
"$py" -I -B tests/pe32/jump.py
"$py" -I -B tests/pe32/switch_stride.py
for check in tls work cvtpi mkdir wait clock dinput_com dsound_com; do tests/pe32/"$check".sh; done
```

Promote fixes into the shared translator, host, renderer or build tools when they follow an API contract or hardware capability. Keep scene names, DLL sets, saves, account data, artwork and visual quality choices in the private port directory. Regenerate from scratch with an unrelated fixture before treating a project-local change as reusable.
