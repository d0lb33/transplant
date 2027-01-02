# Transplant on iPhone and iPad

Transplant extends [DAISY](https://github.com/nullmoth/daisy) with an iOS / iPadOS platform backend (`ios/` + iOS-ported `w64/`) and unified build tool (`tools/build_ios.py`) for converting legally owned **32-bit and 64-bit Windows games and programs** into native `arm64` iPadOS / iOS Xcode projects—**with no JIT required**.

## How It Works

1. **AOT Native ARM64 Lifting (No JIT):** Reuses DAISY’s 32-bit x86 → C lifter (`pe2mac/lift_a64.py`) and cross-compiles the lifted shards with Apple’s iOS SDK (`-target arm64-apple-ios18.0`) into a static archive (`lib<Game>Guest.a`).
2. **iOS 4 GB Guest Window:** Uses public `vm_allocate` + `vm_remap(..., VM_INHERIT_SHARE)` (`runtime/arm64/glue.c`) to map DAISY’s 4 GB-aligned guest address space and shared runtime-image alias without `mach_vm_*`.
3. **Apple Silicon 16 KiB Page Safety:** Uses page-boundary-safe `pe2_zero_guest_pages()` (`runtime/lowheap.c` & `runtime/k32_core.c`) so 4 KiB guest decommits/frees never clobber adjacent guest allocations inside a 16 KiB host page.
4. **Case-Insensitive APFS Paths & Sandbox Seeding:** `runtime/support.c` resolves Windows path spellings case-insensitively on iOS’s case-sensitive APFS with a bounded stat-validated directory cache. `ios/seed_data.m` (used by both `ios/AppHost.m` and `ios/AppHost64.m`) keeps a writable `Application Support/<AppName>/data/` in step with the bundled `data/`: files are APFS clones (no extra space until written), the copy is refreshed whenever the installed app changes, and a file the program has changed or created is never replaced. A `.daisy-seed.plist` beside `data/` records which files are still untouched copies; those are excluded from backup, the program's own files are not.
5. **UIKit + GDI + DirectDraw + Metal Direct3D 9:**
   - `ios/user32_uikit.m` provides a `CAMetalLayer`-backed UIKit canvas (`pe2_window_layer`, `pe2_hwnd_view`, `pe2_window_size`), touch/hover/two-finger right-click pointer input, hardware keyboard mapping, and DirectInput state (`runtime/input.h`).
   - `ios/gdi_uikit.m` provides 8/16/24/32-bpp `CreateDIBSection`/`BitBlt`/`StretchBlt` software surfaces presented via `CADisplayLink`.
   - Upstream `runtime/ddraw.m`, `runtime/d3d9_*.m`, `runtime/dsound.c`, `runtime/xaudio32.c`, and `runtime/winmm_mmio.c` link directly on iOS.
6. **Steam Ownership Verification + Offline Keychain Play (`ios/steam_ios.m`, `tools/steam_ios_helper.py`):**
   - Because iOS/iPadOS has no desktop Steam client, Transplant stores Mac-verified Steam ownership in the device-only iOS Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) so legally owned single-player games can launch offline without tethering to a Mac.
   - **Build-time Mac provisioning (`--provision-steam`):** Verifies ownership via the Mac’s live Steam client (`BIsSubscribedApp` + `GetAppOwner == GetSteamID`), embeds `SteamProfile.plist`, and persists it into the iOS Keychain on first launch.
   - **Live Wi-Fi verification (`--prepare-wifi` / `--wifi`):** TLS-pinned LAN HTTPS helper with Bearer auth that verifies live ownership once and persists the offline profile into Keychain.

## Quick Start

Follow the [porting guide](WINDOWS-GAME-PORTING.md) to stage the game, test on Mac and keep a [per-game record](PORT-RECORD.md). Both PE32 and PE32+ accept `--sdk iphoneos`, `--sdk iphonesimulator` or `--sdk both`. PE32 generates two projects in SDK subdirectories for `both`. PE32+ uses a single project. Regenerate old projects in a fresh directory to include the runtime changes.

Add `--build` to compile unsigned Release products. Add `--ipa /path/to/MyGame.ipa` to build and package the device target, retain the executable and matching dSYM, and write a SHA-256 sidecar. Use `--build-number 2` to distinguish logs across releases and `--display-name "My Game"` for the home screen. Use Python 3.11+ for packaging.

```bash
# Convert a 32-bit Windows game into an iPad Xcode project:
python3 tools/build_ios.py /path/to/game build/MyGame MyGame.exe --auto \
    --name MyGame \
    --bundle-id local.daisy.MyGame

# Optional: verify the project compiles via xcodebuild (without signing):
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild -project build/MyGame/MyGame.xcodeproj -scheme MyGame \
  -sdk iphoneos CODE_SIGNING_ALLOWED=NO build
```

For a 32-bit Steam game that requires Steam at launch, add `--provision-steam` to verify ownership with Steam running and signed in on your Mac (or `--prepare-wifi` for live verification over Wi-Fi). For a 64-bit Steam game, use `--steam account`; the build verifies ownership with Steam on this Mac before translating. Without a profile, Steam calls fail straight away: the build tool warns, and when the game stops the app shows why. Pass `--steam-appid 0` for a Steam game that runs without Steam. `--steam none`, `account` or `game` picks what answers Steam calls in one option ([the three choices](WINDOWS-GAME-PORTING.md#use-the-transplant-app-instead)).

The build tool's own checks run without Xcode: `python3 -m unittest discover -s tests/ios -v`.

### Signing and running on a device

A physical iPhone or iPad requires **Developer Mode** enabled (**Settings → Privacy & Security → Developer Mode**) and a signed, provisioned app. Sign in with your Apple Account in **Xcode → Settings**, open `build/MyGame/MyGame.xcodeproj`, and select your team under **Signing & Capabilities** with automatic signing enabled. Select your device and press **⌘R** to build, sign, install, and run. *(Free Apple Accounts work for development signing but require re-signing every 7 days; a paid Apple Developer account signs for 1 year.)*

#### Signing from Terminal

With your Apple Account configured in Xcode and your device paired, use `xcodebuild` to build and sign from Terminal. If Terminal is using the standalone Command Line Tools, select your Xcode installation under **Xcode → Settings → Locations → Command Line Tools**. Run `xcodebuild -project build/MyGame/MyGame.xcodeproj -scheme MyGame -showdestinations` to find the device ID. Replace `YOUR_TEAM_ID` with your Xcode development team ID and `YOUR_DEVICE_ID` with the matching destination ID.

```sh
xcodebuild -project build/MyGame/MyGame.xcodeproj -scheme MyGame \
  -destination 'id=YOUR_DEVICE_ID' \
  DEVELOPMENT_TEAM=YOUR_TEAM_ID \
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration build
```

Use **⌘R** in Xcode to install and run the app. For future builds, pass `--team-id YOUR_TEAM_ID` to the generator to save the team in the project.

### Demos and probes without a game

If you want to test the AOT memory layout, PE loader, and GUI/touch/storage pipeline without supplying your own game files, three self-authored test apps are checked in:

- **32-bit loader probe (`DaisyProbe`):** [Build and run `DaisyProbe`](../tests/ipados/README.md#build-and-run) on a paired iPad to verify the 4 GB guest window, 32-bit PE loader, and Win32 import calls using a bundled 3 KB fixture.
- **64-bit VA & signal probe (`DaisyProbe64`):** [Build and run `DaisyProbe64`](../tests/ipados64/README.md#build--run) in Xcode on **iPad Simulator** (no signing required) or a physical **iPad** (for real iPadOS virtual-address measurements). It surveys fixed 64-bit VA bases (`5 GiB`–`1024 GiB`), runs a lifted 2 KB `PE32+` fixture with `a64thunks` and `a64_cb()`, and tests `SIGSEGV`/`SIGBUS` PC redirection on demand.
- **64-bit GUI tap-counter demo (`Counter64`):** Convert the bundled 6 KB self-authored 64-bit Windows GUI program ([`tests/ipados64/demo/`](../tests/ipados64/demo/README.md)) directly through Quick Start (`python3 tools/build_ios.py tests/ipados64/demo/data build/Counter64 counter64.exe --auto --name Counter64 --sdk both`) to test window creation, GDI/CoreText rendering, touch tap counting, and persistent `counter.txt` save/restore across relaunches on iPad Simulator or a physical iPad.

## On a Mac

For [64-bit Windows Unity Mono players](WINDOWS-GAME-PORTING.md#unity-mono-on-apple-silicon) the Catalyst builder can prepare managed ARM64 code automatically. The bridge routes requests for Windows Mono to the embedded runtime. The original DLL stays in the game and its place in the translated module list is preserved. On the Unity 2022.3 Mono branch the bridge registers the Windows layer's path and current-directory functions before managed startup. Managed code then sees Windows separators, drive-qualified working and temporary directories, and the same install path as native plug-ins. Managed special folders use the Windows shell mapping, which currently maps them to the same per-game AppData folder. The build compiler and standalone Mono tools keep host path rules. Other fork versions need compatible hooks for this behavior.

`--sdk maccatalyst --build` makes the iPhone and iPad app into a Mac app, with Mac Catalyst. It is new, and takes 32-bit and 64-bit programs. The game code, the settings, the mods and the logs are the ones of the iOS app, and everything is native ARM64: no Rosetta. The Mac app from `tools/build.py` stays the compatibility check, because it can run the game's x86 code as it is.

```bash
python3 tools/build_ios.py /path/to/Game work/mac @games/simpsons-hit-and-run.args \
  --sdk maccatalyst --bundle-id local.daisy.MyGameMac --shader-recipes work/recipes --build
open work/mac/Derived/Build/Products/Release-maccatalyst/SimpsonsHitAndRun.app
```

- Give it a bundle ID of its own, so its files and saves are apart from other builds. They are in `~/Library/Containers/<bundle ID>/Data`: the game under `Library/Application Support`, the logs in `Documents/DAISY Logs`.
- An app of a game that uses Windows' sockets may also accept connections (`com.apple.security.network.server`). A game needs it to join a server over UDP, to host one, and for libcurl to look up names, which it does with a pair of sockets on the Mac's own address. macOS can ask whether to allow incoming connections.
- The app runs in the Mac's sandbox and is signed for the Mac that built it. Another Mac needs a build signed with a Developer ID.
- A Mac Catalyst app loads a shader library that was made for iOS (tested on macOS 27.2), but an iPhone gets none that was made for Catalyst. So one library is made, for iOS, and `tools/port_setup.py` puts it in both apps: `shaders11` for a 64-bit game. A `shaders11-mac` from an earlier Mac build stays in use until there is a library for both or the game's files change. `tools/convert_learned_stages.py --sdk maccatalyst` makes iOS libraries too, because Apple's converter has no Catalyst target.
- A 64-bit game's modules have the same addresses as on an iPhone, so both use the same translated and compiled code. See [Switching between the Mac and an iPhone or iPad](WINDOWS-GAME-PORTING.md#switching-between-the-mac-and-an-iphone-or-ipad).
- The game starts as soon as its app opens. **Launch options** and **Mods** are on the game's page in the Transplant app, under **Settings > Play**. Transplant hands the options to the game when it opens it (`DAISY_OPTIONS`), so a change needs no new build, and the game keeps them for when you open it from the Finder. **Mods > Play Once Without Mods** is for a mod that keeps the game from starting (`DAISY_NO_MODS`). The mods lie in the game's own data, so macOS can ask whether Transplant may read it. Transplant also hands over the game's zip, or its folder if no zip was made (`DAISY_GAME_FILES`, a bookmark that carries the permission into the game's sandbox). A game without its files takes them from there by itself with a progress bar, and one whose zip was moved finds it again. If the zip's drive is not connected or the zip is gone, Transplant says so before the game opens. You choose a zip in the game only when you open it from the Finder before Transplant has opened it. A Mac app that was built before this shows the launch screen until you choose **Build Again**.
- **Picture on This Mac**, below it, has the frame rate, the resolution, the FPS counter, Performance Details and the Metal HUD, for the game that starts from there. **As in the game** keeps what was last chosen in the game's own settings. Anything else is used at each start, as an argument with the name that the game saves the setting by (`-DaisyResolution 900`): macOS lets that stand in front of what is saved, so a game that is built already takes it too. Native goes over as a number larger than any screen, because macOS takes an argument of -1 for a name.
- The on-screen controls start hidden. The gear shows them.
- In a window the game's picture is below the title bar (`ios/GameArea.h`). In full screen it has the whole screen.
- The game's own setting and the Mac's full screen go together (`ios/MacWindow.m`). A game that asks for full screen gets the Mac's, with a space of its own, and one that goes back to a window gets a window. An exclusive swap chain or Direct3D 9 device counts as asking, and so does a window without a frame that is as large as the screen, which most newer games use. A size smaller than the screen without a frame stays in a window. The green button and Control+Command+F always work. They leave the game's setting as it is, and what you chose with them stands until that setting changes, also when you play again. The app never comes to the front for it: while you use another app, the change waits. The window's place and size are kept by macOS, and the app remembers whether it was in full screen.
- A game whose window cannot be resized is given the shape of the whole display, not of the Mac's window, so its picture has no bars in full screen. In a window of another shape it has bars. The first window has the display's shape. A game whose window can be resized follows the Mac's window. `tests/ios/window.sh` tries all of this with a small program for Direct3D 9, 11 and 12. It takes the screen while it runs. Direct3D 10 and OpenGL are not in the app, so there is no program for them.
- A game that takes the mouse holds the pointer in its window. It stands still where it is, and when the game lets go it is where the game has its own (`w64/mac_place.h`), also after `SetCursorPos`. When the pointer leaves the window of a game that does not hold it, the game is told where it is outside, as on Windows. Without that, a game that scrolls at the edges would never stop. **Control+Command** frees it, and a click on the game gives it back. **Command+comma** opens the settings sheet, which also frees the pointer while it is open. Both work with an iPad's keyboard too, in 32-bit games. `ios/CatalystMouse.inc` does this for 32-bit programs and `w64/mac_pointer.h` for 64-bit ones. macOS keeps some releases of a mouse button to itself, such as that of a click on the title bar. So while a 64-bit game has a button down, the app compares it with what the Mac says is pressed, and lets go of one that is not.
- A 64-bit game that asks raw input for its devices finds a mouse and a keyboard (`w64/raw_devices.h`). An iPhone or iPad lists none.
- UIKit on a Mac cancels a key press that no view takes. `pe2_ios_handle_presses` and `w64_ios_handle_presses` therefore keep the presses the game uses to themselves.
- A 64-bit game that starts itself again after a change of its display settings gets a new copy of the app, which plays at once. An iPhone or iPad cannot do that, so the app closes there.
- A 64-bit game that does not take a new window size keeps its picture and its shape, with bars beside it, until it starts again.
- `tools/port_setup.py build --for desktop` makes the older Mac app of a 64-bit game with `tools/daisy64.py`. It has no launcher and no shaders built in, and makes each one the first time the game draws with it.

The Simpsons: Hit & Run has run this way in a scripted test on a Mac with its screen locked: key events took it through the menus, on foot into level 1, to a saved game and back to it after a relaunch, at 60 fps. The pictures checked were the frames the game drew. Not done yet: watching it on a lit screen, holding the mouse pointer for a game that turns its camera with it, a check with a controller, and full screen.

## 64-bit Windows (`PE32+` / `w64`) on iPadOS & iPad Simulator

All 28 `w64/` runtime modules now compile and link natively against both `iphoneos` and `iphonesimulator` SDKs alongside `ios/AppHost64.m`:

- **Core & Memory:** `w64/a64glue.c` (`vm_allocate(VM_FLAGS_FIXED)` image mapping, a stack per thread of the size it was started with (`STACK_SIZE_PARAM_IS_A_RESERVATION`), else what the program's header says and 1 MiB more, from 2 to 8 MiB, stderr logging), `w64/natives.c` (`vm_region_64`), and `tools/a64thunks.py` (3,762 iOS Arm64 thunks across all `w64/` runtime sources).
- **Windowing & Input:** `w64/user32.m` + `w64/win.h` + `w64/menu.h` + `w64/ctl.h` + `ios/AppHost64.m` provide `UIView`-backed windows, touch/hover/scroll/hardware-keyboard input, `UIPasteboard` clipboard, and `UIAlertController` alerts/menus.
- **Graphics & Audio:** Metal **Direct3D 9 / 11 / 12** (`w64/d9glue.m`, `w64/d3d11.m`, `w64/d3d12.h`, falling back natively to `CAMetalLayer nextDrawable` on iOS), CoreGraphics GDI (`w64/draw.h`), CoreText + ImageIO GDI+ (`w64/font.m`), AudioToolbox WASAPI/WinMM (`w64/game.m`, `w64/sys.m`), and `GameController` XInput. Desktop OpenGL (`w64/wgl.m`) is stubbed on iOS.

```bash
# Convert a 64-bit Windows program (auto-detected) for both iPad and iPad Simulator:
python3 tools/build_ios.py /path/to/app64 build/MyApp64 MyApp64.exe --auto \
  --name MyApp64 --sdk both

# Optional: verify the generated project builds for both SDKs without signing:
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild -project build/MyApp64/MyApp64.xcodeproj -scheme MyApp64 \
  -sdk iphoneos CODE_SIGNING_ALLOWED=NO build

DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild -project build/MyApp64/MyApp64.xcodeproj -scheme MyApp64 \
  -sdk iphonesimulator CODE_SIGNING_ALLOWED=NO build
```

You can also try the bundled self-authored 64-bit Windows GUI tap-counter demo ([tests/ipados64/demo/README.md](../tests/ipados64/demo/README.md)):

```bash
python3 tools/build_ios.py tests/ipados64/demo/data build/Counter64 counter64.exe --auto \
  --name Counter64 --sdk both
```

For standalone VA-ceiling and signal PC-redirect testing without your own 64-bit executable, see [tests/ipados64/README.md](../tests/ipados64/README.md) (`DaisyProbe64.xcodeproj`). *(Note: generated 64-bit apps define `DAISY_EXTERNAL_W64_IMAGES=1` so any fixed-VA mapping failure is shown directly on screen in `ios/AppHost64.m` rather than exiting silently before UIKit launches; use `--base64 0x...` in `build_ios.py` to put the modules elsewhere)*

### File sets

A [file set](WINDOWS-GAME-PORTING.md#choose-steam-and-add-files) is opt-in. For a 64-bit game, `tools/variants64.py` resolves the program, its imports and delay imports, PE forwarders and selected plug-ins. The builders verify the materialized files before translation. The private build record and packaged `Providers64.json` describe the selection. The loader uses a table compiled into the game. Files in the game's data, including Windows images retained for reading or integrity checks, cannot add executable code at launch.

A set of a 32-bit game has no provider table. The builder gets a temporary copy of the game with the added files on top, and the added libraries at the end of the list of modules, so that the others keep their addresses. `resolve32` in the same file says which copy of a name the builder finds.

A path-qualified load must match the selected path in the game. A bare name prefers the selected file beside the executable, then a unique selected match. An ambiguous name fails. A selected DLL supplies its own exports. A PE forwarder can name another module or explicitly forward to the host implementation of the same eligible Windows DLL. A proxy that opens the library it replaces from `C:\Windows\System32`, or with `LOAD_LIBRARY_SEARCH_SYSTEM32`, gets the host implementation, unless that name is absent. A missing guest export or a failed attach never triggers a host fallback. The current Windows proxy list is `version.dll`, `winmm.dll`, `xinput1_3.dll`, `xinput1_4.dll` and `xinput9_1_0.dll`. Translated images stay loaded until the game exits.

Use a library app built with file set support for custom packages. The extended game entry carries the provider table. An older host rejects it. The new host also accepts the original entry and existing packages. The process restart between 64-bit games clears module state. To exercise two different selections on a fresh booted simulator, run `bash tests/ios/variants64.sh <UDID>` with clang, llvm-dlltool and lld-link available.

Rebuild a managed project with `tools/rebuild_ios.py <project folder> build` while its file set is selected. The port recreates its inputs and rechecks the plan. Change DLLs through the editor. Original and custom builds reuse ARM64 translations by image contents, module name, assigned address, prefix, translator, Capstone version and `DAISY_A64_*` options. CPU headers affect compilation. Build Again recompiles affected objects from the cached source when a header changes. Data-only changes and a new location can reuse them. A change that moves later modules can require more than one new translation.

### Where 64-bit modules go

When a 64-bit game's executable is in a subfolder, Windows sees the game folder as `C:\Games\Transplant`. A game with its executable at the top level sees `C:\daisy`. Both names work for saved paths. Looking up the game folder with `FindFirstFile` returns the Windows name used in the lookup. `GetFinalPathNameByHandleW` and the current directory use the installation name for that build.

On the iPhone this was measured on (iOS 27.3, the app loaded by another app), addresses end at `0x7180000000`, about 5 GB below that is free, and almost everything lower is taken. A device build puts the modules just under the top; a simulator build, which is a Mac process, puts them at 1 TB. If a device has no room there, the app says which ranges it does have free, on screen and in the log: build again with `--base64` in one of them. The program itself moves too when it has a relocation table, because its usual `0x140000000` is where a large app's own image lies. The addresses are part of the translated code, so `--sdk both` translates twice. The app takes these ranges before it does anything else.

What the program reserves while it runs has to fit there too. A 64-bit Unity player keeps each allocator in regions of 256 MB on a 256 MB boundary and asks Windows for 512 MB to place each one: twenty allocators ask for about 10 GB before the first frame, and the engine crashes when one is refused. Two things handle this. `VirtualFree` in `w64/k32.c` gives back the part of such a reservation the program does not use, for any program. `tools/unity_regions.py` changes the region size in the translated engine to 32 MB, which every build does by itself for `UnityPlayer.dll`; the game's own file stays as it is. It knows the engines of Unity 2021, 2022 and 6000, and changes one only when it finds exactly the places that it expects. Any other engine is translated unchanged and the build prints a warning. If the log says `no addresses left`, start here. Where a request for 512 MB has no room at all, `va_snug` in `w64/k32.c` gives the program an address on the boundary already, and only the 256 MB it will keep are taken. That holds for every program that reserves this way, but it does not make the regions smaller: a game that fills the addresses with regions of 256 MB, such as one with a Unity engine that is not recognised, still runs out.

**Find it on a Mac first.** A Mac has 128 TB of addresses, so a game that needs too many runs there and fails on the device. Start the Mac build of a 64-bit game with `W64_PHONE=1`, and it gets an iPhone's addresses and a memory limit of 3376 MB (`W64_MEMORY_MB` sets another), with everything that the app does when they get few:

```bash
open --env W64_PHONE=1 <game>.app
```

The log starts with `vm: this Mac gives the game an iPhone's addresses`. When a request has no room, it says what uses them, and a line `vm: files with addresses` has the sizes of the files. Lawn Mowing Simulator 2 stopped this way while it loaded, as it did on an iPhone. With regions of 32 MB, and textures that go to files while it loads, it reaches its company screen with a peak of 2.7 GB. The sum of the addresses is about the same as on the device, not exactly, so a game that only just fits still has to be tried there. It says nothing about speed (`w64/like_phone.h`).

For a game with many DLLs, the usual 32 MiB of padding per module can exceed the device's free address range. When that layout would fail, automatic device builds retry with at least 64 KiB of padding and the same 16 MiB alignment. If that still exceeds the range, the builder tries 1 MiB alignment with the same minimum gap. A layout that already fits, a manual `--base64`, and Mac and simulator builds retain their original spacing.

List every DLL the program loads by name, with its path inside the game folder if it is not beside the program. The build tool names each 64-bit DLL it was not asked to translate. A build with `tools/port_setup.py` finds them itself, as the next section says.

### Libraries of a 64-bit game

Two DLLs can import functions or data from each other. Transplant resolves imports and sets up thread storage for the group before its first TLS callback or `DllMain` runs. A plug-in the program opens later goes through the same steps when it is requested. Each DLL receives process attach once.

The 64-bit process environment block exposes the loader lock at `PEB+0x110`. Programs such as Crashpad read its owning thread at offset `0x10` before starting a helper. The owner matches the Windows thread ID during loader callbacks, including nested DLL loads, and returns to zero after the last release.

`--auto` takes the DLLs beside the program that it imports. `tools/libraries64.py` looks through the whole game folder, for the scan and for the build of `tools/port_setup.py`. From the program on, it follows imports, delay imports and names of DLLs in the text of each file. When a library in a folder of its own is used, the others in that folder come too, because an engine puts some names together as it runs. The scan's `libraries` has one row for each 64-bit DLL, with the reason that it is in or out.

Unreal games can load modules by short names that never appear as DLL filenames in the program. For `Game.exe`, Transplant reads `Game.modules` beside it. When that file has a nonempty `BuildId`, Transplant also checks matching `Game.modules` files in the engine and project `Binaries/Win64` folders and in `Plugins/.../Binaries/Win64`. The build IDs must match. Each manifest suggests 64-bit DLLs in its own folder, along with their dependencies. The Libraries page lets you switch these suggestions off.

For a 64-bit Unity player, Transplant reads native imports in the selected game's `_Data/Managed` assemblies. It looks in `Plugins/x86_64` first, then `Plugins`, and follows the native dependencies of the plug-ins it finds. Unity Burst can also name its generated library in a string. The Libraries page identifies the assembly behind each suggestion. Finding these plug-ins alone does not compile the managed scripts.

A Unity game built with IL2CPP has no such assemblies. There Transplant looks in the same two folders for DLLs whose name, without `.dll`, is a whole text in `GameAssembly.dll`, which is how IL2CPP keeps the name of a native import. Burst's library is named in `global-metadata.dat`.

In an Original build, `--late-dll` adds these plug-ins or the manifests' DLLs after the existing imports and before the EXE. This preserves cached DLL translations when addresses stay the same.

These stay out, and the build's log and `built-<target>.json` name each one: Steam's files (the Steam choice decides), anti-cheat, web browsers, libraries that Transplant has its own version of, helpers for NVIDIA and AMD cards, a second file with the same name, packed files, and those that nothing mentions.

A program that opens two or more games as `<game>/<game>.dll` is a collection. Each game that is in the folder can be left out, along with what only it needs. The names of games that are not in the folder are listed.

Microsoft's C++ libraries come from the first of these that has them: a file the person added, or else the newest of DAISY's copy and the one in the game's own `vc_redist.x64.exe`. The 2015 and 2017 installers have no `vcruntime140_1.dll`. If a library is in neither, a build started with `tools/port_setup.py` downloads Microsoft's installer (`tools/ms_download.py`). The scan only says so. The builder gets them with `--runtime-dll`, and the game folder stays as it is.

The setting `libraries` in `port.json` maps the path of a library in the game to true or false, and holds only what differs from the suggestion. `{}` is the suggestion. Without the key, the game is built with `--auto` alone, as before there was a choice, so older ports keep their builds. If nothing beyond `--auto` is needed, the command is the same with and without it. `modules.args` always has `--auto`. The log of the build has the full command. With a [file set](#file-sets) the suggested libraries are added to its plan, and one that lacks something the set requires is left out and named. The desktop build (`--for desktop`) does not use the setting.

The sizes that the app shows are estimates: the image of a module and 7 times its code. Over the 31 modules of one large game on a Mac this gave 787 MB, and the program had 811 MB. Other games were not measured.

### Building a game again

Translating and compiling a large game takes most of the build, and a fix in the runtime does not change that code. Keep the output folder and use what is in it. This works for 32-bit and 64-bit games:

```sh
python3 tools/rebuild_ios.py build/MyGame build --build-number 2 --ipa MyGame-2.ipa  # after a change in ios/, runtime/ or w64/
python3 tools/rebuild_ios.py build/MyGame module Some.dll new/Some.dll /path/to/game --build-number 3 --ipa MyGame-3.ipa
python3 tools/rebuild_ios.py build/MyGame add /path/to/game/Plugins/Other.dll /path/to/game --build-number 4 --ipa MyGame-4.ipa
```

Give it the folder with the `.xcodeproj`. For a 32-bit build made with `--sdk both` that is the folder of one SDK. `build` also brings the project's list of runtime files up to date, so an older project gets new features such as the launcher. `module` translates one DLL at the address it already has, relinks it with the other modules' objects and lists the game's files again. `add` does the same for a DLL the first build left out and moves nothing else. In a 64-bit app it also finds a place in the load order after the DLLs it needs. A 32-bit app finds modules by name while it runs.

Its inputs are the guest archive, `Derived`, and `src64`, `obj64_<sdk>` and `w64_thk` for a 64-bit game or the `m_*` files and `ios_manifest.c` for a 32-bit one. The first rebuild notes which CPU headers the objects were made with (`record` does only that). The runtime-only rebuild links existing objects and refuses an incompatible header change. Use Build Again after changes to `runtime/arm64/x86cpu.h`, `pinned.h` or the 32-bit `runtime/pe2.h`, when a DLL outgrows its place, or to pick up a translator fix. `tests/ios/rebuild.sh` checks this on a small program of each kind.

If Apple's linker stops with `custom section index overflow` or warns that `_a64lift_begin` is too large and reports `B/BL out of range`, keep the project and its cache. **Build Again** or `tools/rebuild_ios.py <project folder> build` can reuse the translated objects. The linker puts the modules' fault tables together in `__TEXT,__a64rows`, with separate start and end labels for each module. The combined object retains function boundaries so the linker can insert intermediate jumps for branches beyond 128 MiB. The rebuild tool replaces an older archive once, after checking the CPU headers.

### Direct3D 11 shaders

A vertex, pixel, compute, hull or domain shader does not have to be in the app. The app rewrites one it lacks as Metal source while the game runs (`w64/dxbc.c`), and iOS compiles that. The system's compiler needs a tenth of a second or more for a new shader and keeps the result for later runs. To hide that, the app starts on a shader in the background when the game creates it, with the ones an earlier run drew first. A draw that comes before its shader or pipeline is ready is left out until it is, so an object can appear a moment late but the game does not stop. As with Direct3D 9, this applies only to depth-tested draws into targets drawn every frame. Others wait, and the log says how long: `d3d11: the program waited 140 ms for ps_…`. It also counts the draws left out. `W64_WAIT_SHADERS=1` waits for every shader, to compare. `D3DReflect`, which some engines use to lay out their data, is answered from the shader itself (`w64/d3dreflect.c`). The first draw that needs a shader or a pipeline waits for it before it is left out, for at most 10 ms in one frame (`wait_a_little`): an object that misses from one pass and not from another flashes. The log has both numbers.

A compute shader cannot be left out like that, because what it writes may be read much later. Metal takes 5 to 800 ms for a new one and then keeps the result on disk, where it costs a tenth of a millisecond. So with the game's first Direct3D 11 shader, two threads of low priority begin to make every compute shader in the app's library, for Metal to keep (`w64/d3d11_kernels.h`). The app holds none of them. The log says when they are done: `d3d11: 1264 compute shaders ready after 43.5 s`, or well under a second from the second launch on. A shader that the game creates is started at once on another thread and the game goes on. Only a dispatch whose shader is not ready by then waits, and the log names it.

A compute shader can share up to 31 blocks of memory between its threads, which is Metal's limit, and each has to be given its size (`w64/d3d11.m`, `binds`). One that is not reads as zero without any error.

Three things are not made on the device:

- Geometry shaders that do more than choose a layer. A build prepares them ([below](#geometry-shaders)). One that is missing draws nothing and is named in the log.
- Shaders that the game compiles from HLSL text while it runs (`D3DCompile`), unless `d3dcompiler_47.dll` is in the build. The app has no such compiler of its own. Halo: Reach crashes without it. The Transplant app includes the copy that came with the game when one of its modules imports it or names it. `tools/build_ios.py --auto` finds only an import, so a game that opens it by name needs it in the list of DLLs.
- Direct3D 12 shaders, unless the build has the experimental [translator](#direct3d-12-shaders-made-on-the-device). A [Mac app](#direct3d-12-shaders) can convert them.

Tessellated draws use Metal's own tessellator (`w64/d3d11_tess.h`). The vertex and hull shaders run as compute shaders before the draw, and the domain shader is the vertex function of a patch. This needs no Mac run and also works when the counts of a draw are in a buffer, as for the water of Unity's HDRP. The processor does not know how many instances such a draw has. There is room for twice as many as the buffer last held, and any beyond that are missing until the next frame.

Buffers that shaders append to or consume from have a counter for each view. `CopyStructureCount` copies it.

Shaders built into the app avoid the waits of the first run. `tools/port_setup.py`, and so the Transplant app, does this in every 64-bit build: `tools/find_d3d11_shaders.py` searches the game's files, and what it finds goes in as `shaders11` in the port folder. It searches again when the game folder changes. It finds bytecode that is stored as it is, in a ZIP file, in a zlib or LZMA stream or in Unity's files. It does not find it in encrypted files or in ones packed another way (Oodle, LZX; for Direct3D 12 shaders in Unreal's archives see [below](#direct3d-12-shaders)), and it leaves a game with more than 25,000 shaders to the device. Name a `--d3d11-shaders` folder in the port's `options.args` to use your own instead. Each compiled shader stays in `shaders11-compiled` in the port folder (`shaders11-mac-compiled` for a Mac), by its Metal source, compiler and options. A build that was stopped goes on from there, and a change in the converter compiles only the shaders it changes.

### Direct3D 12 shaders

With **Precompiled shaders** on, the first 64-bit build searches the same game files and archives for DXIL vertex, pixel and compute shaders with an embedded root signature. It keeps each distinct stage once in `dxil/` under the SDK's shader folder and converts them in batches. The app looks for the exact shader and root pair first. A game can use one stage to supply the root signature for another. In that case the app can use the stage's own conversion if both serialized root signatures are valid and byte-for-byte identical.

If the scan finds more than 25,000 distinct DXIL stages, Transplant reports it and prepares only the executable's shaders and recorded pairs. The Mac Catalyst build records missing shader and root signature pairs in `learn/d3d12` beside the writable data folder. Build again after playing on the Mac to include those pairs in the Mac or device app. With precompiled shaders on, Transplant keeps the complete pairs in `shaders12` in the private port folder. This lets later builds use them even after a change of app name or a fresh scan of the game's files. The converter in the installed DAISY kit prepares the Metal libraries in `sc/` for the destination SDK.

A build without these shaders cannot be helped while the game runs on an iPhone or iPad. When a game asks for Direct3D 12 there and the first four shaders are missing, the app says that it was built for Direct3D 11 only and has to be built again (`none_ready12` in `w64/d3d12_own.h`), and the Transplant app says the same of such a log (`reason` in `tools/port_setup.py`). At the end of a build that has both, it says that changing between them needs no new build.

Most games keep their shaders without a root signature and make that one while they run, so a scan alone cannot tell which pairs there will be. `tools/dx12_library.py` does not need to know. It finds every vertex, pixel, compute, mesh and amplification shader, gives each a root signature made from the shader's own list of what it uses (`tools/dx12_own.py`), and converts it once with Apple's converter. `sc/dx12.own` holds the result: an index by the shader's hash, and Metal libraries packed in blocks. The app maps that file and unpacks a block when a pipeline asks for a shader in it. For each draw and dispatch it then puts the game's root arguments in the shader's order (`w64/d3d12_own.h`). It uses an exact pair first when there is one, then this library, and the Mac's converter last. The log says how many shaders are ready for any root signature.

The shaders come from two places: files that hold them openly, as above, and the shader libraries in the archives of Unreal Engine 5 (`.utoc` and `.ucas`, `tools/unreal_archives.py`). An encrypted archive is reported and left alone. Most Unreal games pack their archives with Oodle, which `tools/oodle` unpacks. The first build that needs it makes that small program with [Rust](https://rustup.rs), which has to be on the Mac, fetches [the library it uses](../tools/oodle/README.md) from GitHub, and keeps the result in `~/Library/Caches/DAISY/oodle`. To use another program, put it at `~/Library/Application Support/Transplant/unpack-oodle` or name it in `DAISY_OODLE`. It reads blocks from its input, each as two 32-bit little-endian numbers (packed size and size) and the packed bytes, and writes for each block its size, or 0 if it cannot read it, and its bytes. Without Rust or such a program the build says so and goes on with the other shaders.

A program may also give Direct3D 12 the bytecode of shader model 5 (DXBC), which Direct3D 11 takes too. Unity games do, and their files hold one copy for both. Apple's converter reads only DXIL, so Microsoft's `dxbc2dxil` makes that first. The library then has these shaders by the hash of what the game gives. Nothing in the files says which interface a shader is for, and preparing them for a game that never uses Direct3D 12 would only make its app larger. So a build does it (`older_for_12` in `tools/port_setup.py`) when the game can use Direct3D 12 at all: a Unity game lists it in its settings, first or not, the launch options ask for it, such as `-force-d3d12`, or the program names Direct3D 12. If it also names Direct3D 11, these shaders are prepared only when the files have no others for Direct3D 12. The game can then change between 11 and 12, in its own settings or with a launch option, on a phone too, and nobody has to build again. Shaders of version 5.1 are always included, because only Direct3D 12 takes them. Only a game that does not offer Direct3D 12 itself needs the launch option before the build for an iPhone or iPad. Shaders in this form in Unreal Engine's archives are not prepared. A launch option cannot add what a game was built without: Unity keeps compute shaders for each interface apart, so a game whose settings do not list Direct3D 12 has none for it. Its own log then says `Kernel '…' not found`, on Windows too, and what they make, such as grass, is missing. Leave such a game on Direct3D 11.

Limits: an `ExecuteIndirect` command that changes root constants, or a root buffer view that the shader reads as a table, needs the exact pair. A shader that asks for a wave size the GPU does not have cannot be converted, and a game does not choose it either. In a game with 62,000 shaders the search and conversion took 80 seconds on an M5 Max and added 550 MB to the app.

For tessellation, and for the exact form of a draw with a [geometry shader](#geometry-shaders), `tools/dx12_merged.py` keeps the stage bytecode, root signature and recorded vertex layout together. The converter tries to fold a simple geometry shader into the vertex shader (`.reqm`). For more complex stages it uses the layout (`.reqx`) to make a vertex shader with its own vertex fetch instructions. That version also needs its `.pull` file. A failed combination is reported separately and can be retried on the next build.

A Mac app of a game that uses Direct3D 12 also carries Apple's converter and converts the vertex, pixel and compute shaders that were not prepared while the game runs (`w64/d3d12_convert.h`). `shader_converter` in `tools/build_ios.py` puts `Contents/Helpers/conv12` and its library from the installed DAISY kit in the app. It also adds `dxbc2dxil`, which goes first when the program gives a shader as DXBC. They run in the app's sandbox and need Rosetta. One shader takes about 25 ms, and the first after a build a few seconds, on the threads that make the pipelines. The results stay in `learn/d3d12/out2` for the next start, and the requests still go into the next build, for an iPhone or iPad too. The log names the first 20 converted (`d3d12: converted …`) and the first 20 that stay missing, then says how many are missing each time the number doubles. New combinations with a geometry or tessellation stage still need a build. iOS does not let an app start another program, so there every shader has to be built in.

#### Geometry shaders

The same is done for tessellation in Direct3D 12: a vertex, a hull and a domain shader (`patches` in `tools/geometry.py`). See the end of this part.

Metal has no geometry stage, so a vertex and a geometry shader become one shader that reads its own vertices. A build makes these from the game's files, before anyone has played (`tools/geometry.py`):

- **Which belong together.** In a Unity game, the programs of one shader. In Unreal Engine's archives, the shaders of one shader map. Elsewhere, any two of which one takes exactly what the other gives. At most 600 pairs are made, and the build says so if there are more.
- **Any vertex layout.** The shader reads a row for each vertex input with its stride, its step for instances and its format (`tools/stagemerge.py`, `merge` with no layout). The app fills in the rows for each draw (`form12` and `inputs12` in `w64/d3d12.h`).
- **Any root signature** in Direct3D 12. The pair has one of its own with the places of both stages, and the app puts the game's arguments in that order, as for the other shaders from the game's files. The file is `sc/own_<hash>`.

A run on a Mac still records the layouts it drew with, and the next build makes a shader for each. The app takes that one first, since it does not have to look up the format. Both draw the same picture (`tests/ios/test_geometry.py`).

**Tessellation.** Direct3D 11 draws with Metal's own tessellator and needs nothing from a build. In Direct3D 12 the vertex, hull and domain shader become one shader, and that is made from the game's files too: for the sets of a Unity shader, or an Unreal shader map, in which each stage takes what the one before gives. They also fit any vertex layout and root signature. The build says how many sets it found and how many it can use.

Each set is made in two forms (`patches` in `tools/stagemerge.py`, with `tools/tessellate.hlsl` around the game's stages). The fast one is an amplification and a mesh shader, and runs each stage only as often as Direct3D would. The slower one is a single vertex shader that runs all three stages again for every vertex it gives out. It is there for devices without mesh shaders (before A14 and M1), and for sets of which the fast form cannot be made: the build then says how many have only the slower one. `W64_NOMESH=1` uses the slower form everywhere, to compare the two.

Not covered: an `ExecuteIndirect` command that changes a vertex buffer of such a draw, geometry shaders of Direct3D 12 games in archives that the build cannot read, and pairs that the game puts together from shaders of two shader maps when more than 64 fit.

#### Direct3D 12 shaders made on the device

`--device-shaders` of `tools/build_ios.py`, `device_shaders` in `port.json` or **Make missing DirectX 12 graphics while playing** in the Transplant app lets the app make vertex, pixel and compute shaders it was not built with. It is experimental and off by default. What was prepared is used first, then Apple's converter in a Mac app, then this. `W64_MAKE12=0` turns it off in an app that has it, and `W64_MAKE12=first` puts it before Apple's converter, to compare the two on a Mac.

`w64/dxil_metal.cpp` turns the shader's DXIL, or the older DXBC that Unity gives to Direct3D 12, into SPIR-V with dxil-spirv and that into Metal source with SPIRV-Cross, and changes the source so that the function finds its resources in the order of `w64/d3d12_own.h`. One result therefore fits every root signature. Metal compiles the source (`w64/d3d12_made.h`) on the threads that make pipelines, and the draw is left out until it is ready. The source stays in the app's caches (`learn/d3d12/made` on a Mac) under the shader's hash and `DXIL_METAL_VERSION`. Raise that number with every change of the translator. iOS keeps what it compiled from the same source, so a later launch gets it back in a few milliseconds.

`tools/dxil_kit.py` fetches fixed commits of dxil-spirv, dxbc-spirv, SPIRV-Cross and SPIRV-Headers from GitHub on the first build with the option, checks them, and keeps the libraries it compiles in `~/Library/Caches/DAISY/dxil`. They are under the MIT, Apache 2.0 and BSD licenses, which the app carries in `ShaderTranslatorLicenses.txt`. They add about 5 MB to the app.

What it does not make: geometry, tessellation, mesh and amplification shaders, arrays of resources, a wave size other than 32, 64-bit atomics and cooperative matrices. The log gives the reason (`d3d12: cannot make … here: …`), and the shader is missing as without the option. Its results can differ from Apple's in the last digits. If one object is drawn in two passes and only one of them has a prepared vertex shader, that can show as flicker. Prepare both or neither.

Metal makes typed views of a buffer at multiples of 16 bytes only. For one that starts in between, the descriptor says how many elements to skip. Shaders made here add them, and `tools/msc12/target_os.c` has Apple's converter do the same. A build converts shaders again that were converted without it.

In the app of many games the app itself needs the translator, not the game's package. `python3 tools/port_setup.py phone-app` puts it in as soon as one 64-bit game in the Transplant folder has the switch on, and an app that was made before that counts as out of date, so its next update brings it. `--device-shaders` puts it in without such a game.

`tests/ios/test_made12.py` compares small shaders, in both forms, with Apple's converter. `tests/ios/shaders12.sh <booted simulator UDID, or mac>` runs a Windows program in an app that was built without its shaders. To see a whole game with the translator's shaders on a Mac, build it with the option and start it with `W64_MAKE12=first` and `W64_SC=/none`, which leaves the prepared ones out.

`W64_CLICK="40:860,877 62:101,341"` clicks in a 64-bit game on a Mac after that many seconds, at that place of its picture, so a run can get past a menu with nobody at the Mac.

The runtime reads each stage library into memory so that keeping a Metal function alive does not keep its file open. If the log reports `d3d12: cannot load`, check the accompanying error before collecting more shaders. A shader can already be in the app and fail to load.

After presenting a Direct3D 12 frame, Transplant clears a back buffer marked `DISCARD` or `FLIP_DISCARD` once Metal has copied the image for display. This prevents old cursor and overlay pixels from appearing when the buffer is reused with an incomplete background. Sequential swap chains keep their contents.

**Precompiled shaders** in the Transplant app's settings, `prepared_shaders` in `port.json` and `--no-prepared-shaders` of `tools/build_ios.py` can leave the prepared shaders out for testing. Direct3D 12 games can show a black screen in that case. What was prepared stays in the port folder. iOS and macOS keep what a game compiled before, so only the first run of a new install shows the whole cost. Geometry and tessellation stages are not made on the device and are missing then.

By hand:

```sh
python3 tools/unity_shaders.py "/path/to/game/Game_Data" work/dxbc
python3 tools/build_dx11lib.py work/dxbc work/shaders --sdk iphoneos --jobs 8
python3 tools/convert_learned_stages.py /path/to/mac/learn work/shaders/sc --sdk iphoneos --stages work/dxbc
python3 tools/build_ios.py ... --sdk iphoneos --d3d11-shaders work/shaders
```

A pipeline, which joins a vertex and a pixel shader with the state of a draw, takes 5 to 50 ms the first time it is needed. It cannot be made with the app, because only the running game says which ones it uses. Each one is written down (`w64/d3d11_pipes.h`), and later runs make them again in the background while the game loads. The log says `d3d11: preparing … pipelines from earlier runs`.

Pixel and compute shaders are compiled with relaxed maths, which Direct3D 11 allows and which lets the GPU join and drop operations. Vertex and domain shaders keep exact maths: a game often draws a triangle in two passes, and both must put it in the same place.

The third step is for geometry stages, which are merged into one vertex shader. It also merges tessellation stages, for draws that Metal's tessellator cannot do, such as those with a geometry shader. A geometry shader is also made into a mesh shader, which runs once per input primitive instead of once per output vertex; devices with an A14, M1 or later use it. Merging for one vertex layout needs a Mac run, which records it in its `learn` folder. `tools/port_setup.py` also makes a form for [any layout](#geometry-shaders), without a run. With `--stages`, every combination of a recorded shader's programs is made, not only those the run drew with. Skip the step when `stages.json` is an empty list. For another engine, use `tools/find_d3d11_shaders.py`, or the `.dxbc` files of a Mac run's `learn` folder, in place of the first step. Metal libraries are for one system only: make them again with `--sdk iphonesimulator` for the simulator.

`w64/dxbc.c` is `pe2mac/dxbc.py` in C and has to write the same text. After a change in either, run `tests/ios/test_dxbc.py`; `DAISY_DXBC_DIR=<folder of .dxbc>` adds a game's own shaders. `tests/ios/shaders64.sh <booted simulator UDID>` draws and computes in an app that was built without shaders, then in one that has them from the program's file.

**Read-only depth.** A Direct3D 11 depth view made with `D3D11_DSV_READ_ONLY_DEPTH` or `_STENCIL` writes nothing, whatever the depth-stencil state says, and a shader may read the same buffer during the pass. Water and soft particles do that. Metal can sample an attached depth buffer only while nothing writes it, so `depth_state()` in `w64/d3d11.m` turns the writes off, and a waiting clear is carried out before such a pass. When this goes wrong, the effect shows in squares the size of the GPU's tiles. A game that copies its depth first, as some do with multisampling, does not show it. `tests/ios/test_read_only_depth64.py` checks it.

### How far a game may be ahead of the GPU

A swap chain can give the game something to wait for before it starts a frame (`DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT`). Here it is a semaphore, with Direct3D 11 and 12, and it counts as in Windows: one frame until the game calls `SetMaximumFrameLatency`, at most 16, and one more each time the GPU is done with a frame that was shown (`w64/frame_latency.h`). Unity uses it in a window, in borderless full screen, and always with Direct3D 12. With it, Unity's first thread works on a frame while its render thread still draws the one before. In exclusive full screen with Direct3D 11, Unity waits for its render thread instead, on Windows too, and the two take turns.

### Direct3D 12 pipelines

A Direct3D 12 game describes a whole pipeline and asks for it at once, often in the middle of play. `Create*PipelineState` copies the description and returns, and other threads make the Metal pipelines (`w64/d3d12_pipes.h`): as many at once as half of the processors, and a third more for those that a draw already asked for. A draw that comes before its pipeline is ready is left out until it is, by the same rule as Direct3D 11: only depth-tested draws into targets drawn every frame. Particles and lights, which are often drawn without a depth test, may be left out too: they are only blended over the picture, which stays as it was before them. That needs a pipeline that blends every target with what is there and writes neither depth nor stencil, a depth buffer behind it, and targets that begin anew each frame (cleared, shown on the screen, or in memory that other textures use too). These wait instead:

- a compute pass
- any other draw without a depth test. Also a blended one of at most six vertices, or an indirect one that reads no vertices, because it may cover the whole picture; and one into a target that may keep its picture, where it would be missing for good
- a draw into a target drawn for the first time or not for a while. A target whose memory in a heap other textures use too cannot keep its picture, so a new one counts as drawn every frame when those of its size and format were in the last ten
- a draw whose shader also writes to a buffer or texture, or takes its resources straight from the descriptor heap, which does not say if it writes
- a draw counted by an occlusion query

When a level or a new graphics setting begins, every target is new, and the first frame asks for hundreds of pipelines. On an iPad the game stood still for 7 to 8 s then. A target with the shape of the swap chain and at least a third of its height is the view itself, which is drawn every frame (`screen12`). Draws into one wait only for the first half second and are left out after that, so objects appear over the next moments. Shadow maps, reflections and small pictures, which a game may draw once and keep, are still waited for.

A dispatch is never left out. So from the game's first pipeline on, two threads of low priority make every compute shader of the game's files, for Metal to keep (`own_kernels` in `w64/d3d12_own.h`), as with Direct3D 11. The log says `d3d12: 1409 of 1409 compute shaders ready after … s`. Engines with more than 3,000, such as Unreal Engine 5, are left alone, because that would take many minutes.

A draw that waits makes the pipeline itself if no thread has started on it. While a game loads, at most 256 pipelines are queued and its own threads make the rest, so they do not pile up behind the first scene.

Direct3D 12 gives the vertex strides with the draw. A stride other than the packed one needs another Metal pipeline, also made in the background. To make each only once, a pipeline starts with the strides of the draw that waits for it, of an earlier run, or of the last draw with the same vertex layout. The strides used are kept in the app's Caches folder (the learn folder in the desktop Mac app), and the next launch makes those pipelines before their first draw.

The log says how long the program waited and why (`d3d12: the program waited 140 ms for the pipeline … (no depth test)`), names the target when that is the reason, adds the waits up by reason every 300 frames, and says how many draws were left out. The line of a hitch counts them under `pipelines`; several threads can wait at once, so that can be more than the frame took. `W64_WAIT_SHADERS=1` waits for every pipeline, to compare. Direct3D 12 shaders themselves have to be built in, or the build needs the [translator](#direct3d-12-shaders-made-on-the-device).

### Steam in 64-bit programs

There is no Steam client on iOS. In the original automatic mode, `w64/steam_none.c` answers for `steam_api64.dll` by default and the game's own copy is left out of translation.

- `--steam account --steam-appid <ID>`: Steam on the Mac, open and signed in, confirms during the build that the account owns the game. The app then keeps that profile in the Keychain (`ios/SteamProfile.m`), and `w64/steam_account.c` answers as Steam does offline. The player is known and owns this game. There are no friends, achievements, cloud saves, DLC or online servers, and no ticket is made up. The same check asks Steam which of the game's add-ons the account owns. One that is owned counts as installed when its files came with the game, which Steam's `appmanifest_<ID>.acf` shows. Without that file, owning it is enough. An add-on bought or downloaded later needs a new build.
- Without it, starting Steam fails, nobody is signed in and nothing is owned. A game that continues without Steam runs; one that requires it stops.

A 64-bit program protected with SteamStub v3 needs `--steam account`. Transplant verifies ownership first, then unpacks working copies of the executable and any protected DLLs under the build output for translation; the game folder is not changed. Supported versions are x64 3.0.0, 3.1.0 and 3.1.2.

`--prepare-wifi` and the direct `--steam game` switch are for 32-bit programs. `tests/ios/steam64.sh <booted simulator UDID> <App ID you own>` checks the automatic 64-bit modes with a small program.

For a 64-bit game, `{"op":"steam","value":"game"}` selects the game's own Steam files. Only selected guest libraries answer those names. They receive no host account, callbacks or tickets. A DLL requiring a Windows Steam client may fail. Other preset values are `off` (no provider), `none` (stand-in), `account` (verified offline profile) and `bridge` (guest API with the Mac client bridge). Only the native ARM64 desktop builder, `port_setup.py build <port> --for desktop`, supports the bridge. Use Catalyst, iPhone/iPad or a library package for the stand-in or account. SteamStub preparation still requires verified ownership.

### International domain names in 64-bit games

Transplant supplies `normaliz.dll!IdnToAscii` through `w64/normaliz.c` on Mac, iPhone and iPad. The game can ask for a buffer size first. Counts include the final UTF-16 zero only when the input includes it. The implementation uses the system ICU for Unicode domain names and supports the default mode, `IDN_USE_STD3_ASCII_RULES` and `IDN_ALLOW_UNASSIGNED`. Email-address fallback and raw Punycode flags return `ERROR_INVALID_FLAGS`.

For a game package, update the Transplant library app as well. The host supplies the function. Run `python3 -B tests/ios/test_normaliz64.py` for conversion and error cases and `bash tests/ios/variants64.sh <booted simulator UDID>` for a translated Windows import.

### Large game engines in 64-bit programs

Unreal, Halo's own engine and the libraries around them ask for more of Windows than a small game does. These parts answer on Mac Catalyst, iPhone and iPad alike.

- **Windows events** (`w64/k32.c`). A 64-bit program can store an event handle in a signed 32-bit field and recover it unchanged, as Crashpad checks during startup. Opening or duplicating an event gives the caller a separate handle to the same event. The last close releases the name. A pending wait keeps the event alive until the wait ends.
- **Processor groups** (`w64/k32.c`). `GetLogicalProcessorInformationEx` reports one group with up to 64 logical processors, one package and one NUMA node. It shares core masks and cache records with `GetLogicalProcessorInformation`. If the host cannot report its CPU count, the game sees one processor. The host still schedules threads.
- **Web requests** (`w64/winhttp.m`): `winhttp.dll` on the system's own HTTPS. Certificates are always checked, and a program cannot turn that off. Plain `http` is refused by the system except on the local network. A build with `--offline` reaches nothing. `W64_NTRACE=1` logs the method, host, path and answer of each request, never its query, headers or body.
- **Encrypted connections through Windows.** Some online libraries, such as Epic Online Services, use the TLS that comes with Windows (Schannel). `w64/schannel.c` provides it with Apple's Secure Transport. A server's certificate is checked by the rules of the Mac or device, for the name the game asked for. A game that brings its own list of roots is held to that list (`w64/cert.c`). The newest version is TLS 1.2, so a server that takes only TLS 1.3 cannot be reached this way. Client certificates and servers are not supported.
- **Keys** (`w64/keys.c`): `bcrypt.dll` signs and checks with ECDSA (P-256, P-384, P-521) and RSA, and encrypts with AES in CBC and ECB. GCM is not there.
- **Sign-in pages** (`w64/cef.m`): a program that shows a web page through `libcef.dll` (version 3.3071.1611, the C interface) gets the system's web view, in a sheet over the game with the site's name on top. What is typed goes to the site only: the program sees the addresses, as it would on Windows, and an empty picture of the page. **Close** puts the sheet away and leaves the program's own window, whose own button cancels; a click in that window brings the page back. Links that open a window go to the device's browser. JavaScript calls into the program, requests that the program answers itself, developer tools and printing are not there. `W64_TRACE_BROWSER=1` logs the calls between the two.
- **Saved sign-ins** (`w64/cred.m`): what a program keeps with `CredWrite`, such as the tokens of a sign-in, is in the device's Keychain, for that device only. It is in no backup, shared save or log. An app signed without a Keychain group, as a test build on a Mac, has none: the sign-ins are then in a file that only the user can read, in the app's own `Application Support` folder.
- **Job objects, times and copies** (`w64/engines.c`): a program can make a job, join it and ask what is in it. It is always the only one in it. A limit that Windows would enforce, such as one on memory, is refused. `QueryProcessCycleTime` counts at 3 GHz, like the time stamp counter. Old CryptoAPI keys, symbols and recording through DirectSound fail with Windows' own codes.
- **Sound conversion** (`w64/acm.c`): `msacm32.dll` converts PCM between rates, 8 and 16 bits, mono and stereo. Compressed formats are answered "not possible".
- **Objects let go of while they are set**: a game may release a buffer, view, state or shader, on any thread, and go on drawing with it. Direct3D 11 keeps it until it is no longer set. A buffer slot with nothing in it reads zeros. `ResizeBuffers` frees such views of the back buffer first, since it is refused while anything has one.
- **Lists that threads share** (`w64/gap.c`, 32-bit in `runtime/sys_more.c`): `QueryDepthSList` counts the entries. A game that asks before it reads its messages never read any while the answer was always 0.
- **Buffers that a shader goes past**: as in Windows, a Direct3D 11 shader reads zeros past the end of a structured or raw buffer, and what it writes there is dropped. Without that check, Halo: Reach moved 32,768 particles in a buffer for 512 in each frame and wrote over the constants of other draws: objects flashed white or black, or jumped, for one frame. A recording lists such changes as `late`.
- **Large blocks of memory**: iOS ends an app whose own memory passes a limit. Memory that belongs to a file does not count, because the system can write it out when it needs room. So a 64-bit game's blocks of 16 MB and more, and its larger modules, are temporary files without a name (`w64/disk_memory.c`). Smaller blocks from `VirtualAlloc` are cut from files of 64 MB: Unreal's allocator takes pieces of 64 KB, and Satisfactory holds 2.4 GB in them. While there is room nothing is written. The space is reserved on the disk first and 2 GB have to stay free; otherwise the block is ordinary memory. What a program commits inside a reservation is cut from such files too, 64 KB at a time (`va_file` in `w64/k32.c`): Unity reserves its heap in regions of 256 MB, and 1.1 GB of a city builder's menu was in them. `VirtualQuery` still answers one region. Unity's C# heap is in files of 64 MB (`w64_heap_take`, docs/UNITY.md 9), and so is every Direct3D 11 buffer of 64 KB or more that only the GPU writes (`filed` in `w64/d3d11.m`). In Direct3D 12 the large buffers that GPU-only ones are cut from are in files while 1.5 GB of addresses are free (`w64/d3d12_lots.h`), and so are the buffers and heaps that the program writes or reads itself. They still take real memory while there is room; when there is not, iOS writes them out and reads them back, which can be seen as a stutter. Two things would read far more than they need, and do not. Metal reads in a whole mapped file when the GPU uses any part of it, so a texture that comes back from a file is given a map of its own pages only (`shelf_part` in `w64/d3d11_park.h`), with at most 256 MB of them waiting for the GPU. And a block that is used again has to be zero: where its old contents were written out, the zeros go to the file and nothing is read first (`clear` in `w64/disk_memory.c`). `W64_DISK_MEMORY=0` turns it off. This lowers what counts, not what the game touches: a device with little memory reads and writes more. 32-bit games do not use it. So far it was measured on a Mac only.
- **Large textures at half their size**: a device that allows an app less than 4.5 GB in total keeps compressed textures of 1024 pixels and more without their largest level. Direct3D 11 and 12 do the same, and the game is still told the full size. The log then says `textures of 1024 and more are kept at half their size`. Textures that a game draws into or writes from a shader are left alone. In Direct3D 12 nothing says beforehand that a game will read a texture back: the log then names the level that is not there. `W64_HALF_TEXTURES=1` turns this on everywhere, `W64_HALF_TEXTURES=0` off (`tests/ios/test_half_textures12.py`).
- **Textures that nothing uses**: a 64-bit Direct3D 11 game often keeps far more textures loaded than it shows. Those that nothing used for 10 seconds of play leave the graphics memory for temporary files, and come back in full quality when a draw, a copy or a new view uses them (`w64/d3d11_park.h`). Textures that a game draws into leave as well, but for depth and those with more than one sample. At most 8 MB leave in a frame, or one larger texture. While it is on, a new texture starts in a file and gets graphics memory at its first use, so a level that loads has no peak from hundreds of textures and the copies they are filled from. The files take addresses only while textures go to them or come from them, and for three seconds after that, and only 24 files at a time: when a new scene brings back more at once, the first ones are waited for. This starts when the app has a memory limit and is past half of it, which every new texture looks at too, because a game that loads may draw no frame for a while. On a Mac it is off. `W64_PARK_TEXTURES=1` does it always, `0` never, and `W64_PARK_AFTER` sets the seconds. The log says how much is in files, how many came back, and how many of the files have addresses. Textures that the game draws into, shares or maps stay, and so do those of 32-bit games.
- **Very large textures that fill up in parts** (`w64/d3d11_tiles.h`): a game with virtual texturing makes one or two textures of hundreds of MB and writes a page of them when it needs one. Metal gives an ordinary texture all of its memory at the first write, so a city builder's two caches took 980 MB for the first page. A Direct3D 11 or 12 texture of 128 MB or more that starts empty, and that nothing draws into, now gets memory only for the parts that were written, 16 MB at a time. A cache that the game fills completely takes what it took before. This needs macOS or iOS 26.4; older systems and the iOS Simulator make the ordinary texture. Such a texture does not leave for a file. `W64_TILES=0` turns it off, and the log says how much was written.
- **What takes the memory**: `W64_MEMORY_LIST=30` writes a list of a Direct3D 11 game's textures and buffers to the log every 30 seconds (`w64/d3d11_list.h`): totals by use, how much is in files, how much nothing used for 10 seconds, and the largest groups. Memory that is in the log's graphics number and not in this list belongs to the graphics driver. On an M5 Max that was about 600 MB for Lawn Mowing Simulator 2.
- **The same for Direct3D 12** (`w64/d3d12_park.h`): the switches and the files are the same. A game hands its textures over in tables that the GPU reads by itself, so a texture stays the same object with the same number and only its memory goes. It may leave when no table that the GPU can see names it and no unfinished command list copies it or draws into it, both for 10 seconds of play. When the app comes near its limit, as while a level loads, one leaves a tenth of a second after the copies that fill it are done (`press12`). The game writing it into such a table, or recording a copy, brings it back before the next job runs. A game that keeps every texture in one table for good (bindless) saves nothing. New textures do not start in a file here. Textures that the game draws into leave as well, but for depth. The `d3d12: memory:` line of the log is followed by how much could leave and how much is unused now, also where nothing leaves, as on a Mac. Each copy has a map of its own of the place in the file, so Metal does not see that two of them use the same bytes. They wait for each other with a fence (`shelf_pass` in `w64/d3d11_park.h`).
- **Direct3D 12 textures that take turns** (`w64/d3d12_heaps.h`): a game may place several textures in the same part of a heap and draw into one after the other. Each used to get memory of its own: when the camera moved fast in Satisfactory, what it draws into went from 0.5 to 2.1 GB. Now those of a heap share its memory once they overlap and come to more than its size. A Metal heap takes its full size at the first use, so until then each keeps its own. Buffers do not share yet. The log says how many textures take turns, and how large the buffers are that could.
- **Threads that wait** (`runtime/parking.h`, `w64/k32.c`): every sleeping thread has a semaphore of its own. An event, semaphore or mutex wakes only those that wait for it, and `WakeByAddressSingle` one thread that sleeps on that address, in 32-bit programs too. Before, one condition woke all that waited on addresses or on several things, and each of those looked again every millisecond. In Satisfactory a quarter of the processor time went there. A small program with 12 job threads and 24 others that wait takes 1.6 s of processor time for what took 74 s (`tests/ios/waits64.c speed`).
- **Paused threads** (`w64/k32.c`): the garbage collector of Unity pauses every thread of the program, reads where each one is and lets them go on. In between, nothing may need a lock that a paused thread can hold. Asking the system for another thread's port takes such a lock, so each thread's port is kept from its start. Before that, Lawn Mowing Simulator 2 once stood still for good while it loaded a level: every thread waited for one that was paused (`tests/ios/test_pauses64.py`).
- **Threads that give their turn away** (`runtime/yield.h`): an engine's job system calls `SwitchToThread` or `Sleep(0)` again and again until the last job is done. Each call goes into the system, and the core stays at full speed for nothing. After 50 µs of that the thread now rests for 50 µs between two looks. Work in between starts the count anew. `PE2_SPIN_REST=0` turns it off (`tests/ios/test_yield.py`).
- **Packed instructions** (`pe2mac/lift_a64.py`: `tops`, `pack`, `blendv`): written as a loop over the lanes, the compiler made up to 145 instructions of one `pshufb` or `pblendvb`, 48 of `pmovmskb` and 26 of `packssdw`, which Unity's culling uses for every object. They are 2 to 8 now (`tests/ios/test_lane_ops.py`, and every form against an x86 processor in `tests/arm64/certify.py`).
- **Math with single numbers** (`pe2mac/lift_a64.py`): x86 keeps what stands above a number in an SSE register, and ARM64 clears it. Putting each result back beside the old lanes took longer than the math. Now that is only done where something later reads those lanes (`lanes_alive`) and they are not 0 already (`lanes_zero`). A comparison leads straight to its branch (`cond`), constants near each other share one address (`nearby`), and an access no longer writes xmm8 to xmm15 to memory first: the fault table says which host registers have them (`placed`, `a64_late` in `runtime/arm64/pinned.h`). Unity's noise, rotation and terrain functions take about 20 to 30% less time. `tests/ios/test_scalar_math.py` runs random programs as x86 and as ARM64 code and compares every bit, also at a fault. Use it after a change there: the certifier takes one instruction at a time and does not see a lane that is missing later.
- **Registers that calls keep, and loops in one piece** (`tests/arm64/patterns.py`): xmm6 and xmm7 stay in registers from function to function, as xmm0 to xmm5 do. Programs keep numbers there across calls, and every use read them from memory. Loops that Clang made, as in Unity's Burst code, had `nop`s before them that split them from their function; those are left out. In a test of 18 kinds of code translated 64-bit programs take 5% fewer processor cycles on average, and 25 to 30% fewer for noise functions and for C# code that calls a lot. 32-bit programs gain nothing on average: short functions and deep recursion take about 11% fewer, and two of the 18 more (12 and 29%), where the compiler put the same instructions in another order. The code is 1.4% smaller.
- **The smaller and the larger of two numbers** (`sse_minf` and its like in `runtime/arm64/x86cpu.h`): x86 answers the second of two zeros, and the second number where one is a NaN. Where the second is a constant, clang made `fminnm` of it, which answers otherwise. So it is not told that it is a constant.
- **Automatic resolution** (`daisy_next_lines` in `ios/PerfMonitor.m`): a size that is too much for the graphics chip is lowered step by step. If two steps in a row do not make a frame take less, the size from before them is back and stays for at least two minutes. An iPhone or iPad that runs out of power slows its graphics chip, and then a smaller picture only looked worse: one game on an iPad went from 900 to 540 lines and its frames took as long as before (`tests/ios/lines.m`).
- **Slim locks** (`w64/slim_lock.h`): a running thread may take a free `SRWLOCK` although others sleep for it, as in Windows. The C library's lock goes to the next sleeper instead, so all stand still until that one has woken up. In a very large factory of Satisfactory 17 threads update it together, and each spent about 55% of the frame waiting for one such lock. In a small program 12 threads that take turns need 0.16 µs for one, not 2.7 µs (`tests/ios/slim64.c speed`). A sleeper that came too late three times is given the lock.
- **Returns stay near** (`A64_RETURN` in `runtime/arm64/pinned.h`, `LINK_GUEST` in `tools/buildcache.py`): a translated function ends in a `ret` of its own. It used to jump to one that each file had, and Apple's linker merges code that is the same when it optimizes: it kept two of Satisfactory's 2,500. A jump reaches 128 MB, so in 1 GB of code most returns went through several others first, and about a quarter of the processor time in a very large factory was spent there. Every link of translated code also turns the merging off, so that no other function ends up far from who calls it.
- **Nothing twice around a call** (`tests/ios/test_short_code.py`): a translated call needs its return address before and after it. The address was built twice, from three instructions each, and the compiler made a frame as well. Now the call keeps the address on our stack beside the processor's own (`A64_BL` in `runtime/arm64/pinned.h`). What stores the registers for an error of the program, such as the `int3` that compilers put behind a call that does not return, is there once (`A64_STOP`). Several fields read through one pointer are checked for alignment once, because the compiler may copy more code to skip a check it has made (`GUEST_CC` in `tools/buildcache.py`, which every build uses). A large C++ module gets 5% smaller and one of Burst 4%. A test with many calls runs 6% fewer instructions and takes 1.5% less time. Loops without calls are as fast as before.
- **Older math of 32-bit games** (`x87_plan` in `pe2mac/lift_a64.py`, `tests/ios/test_random_x87.py`): games from before about 2010 often do their math on the x87's stack of eight registers. Each instruction looked up where the top of the stack is, and read and wrote memory and a tag. Now the translator works that out once for each function, and the registers are ordinary ones until the function calls or ends. Math made for x87 takes 67 to 76% less time in five of the six kernels of `tests/arm64/patterns.py` that have much of it, and 33% less in the sixth. In a library of Microsoft's from 2005, 99.9% of the x87 instructions are done this way, and its code is 9% smaller. 64-bit games do their math in SSE and do not change. `DAISY_A64_X87=0` in front of a translation turns this off.
- **AVX is not offered** (`a64_avx_of` in `runtime/arm64/x86cpu.h`, `tests/ios/test_avx_offer.py`): many games have their math twice, for SSE and for AVX, and ask the processor which to take. Here SSE is faster: the kernels of `tests/arm64/patterns.py` took up to 2.8 times as long in AVX. Only a 64-bit program that was made for AVX as a whole (nine of ten vector instructions in one of its modules, and more than 1,000) is told that it is there, as it may not start otherwise, and only if every AVX instruction in the game was translated. `W64_AVX=1` offers it to any such program, and `W64_AVX=0` to none. AVX code that a game runs without asking works either way.
- **Direct3D 12 passes that overlap** (`w64/d3d12_order.h`): the GPU finds out where the triangles of one pass are while it still draws the one before. All work of a queue used to wait for all earlier work, so that never happened. Now only the drawing does. The first part of a pass waits for the last work that can have written to a buffer, when a barrier says that one has changed or a command list begins, and for everything only if its shader reads textures or writes and one may have changed. A shader that does not say what it uses waits as before. `W64_OVERLAP=0` turns this off, to find out if it is behind a wrong picture. A list may not know that an earlier one wrote a texture that its vertex shaders read. It used to close the pass and begin it again to wait for that, which stores and loads every target. A second fence, for the last barrier that gave a texture to these stages, is now enough.
- **Direct3D 12 work is handed over in batches** (`w64/d3d12_queue.h`): handing a command buffer to Metal costs the processor about the same whatever is in it, and Unity gives some 60 lists and 30 signals in a frame. The lists of a call go together, signals go into the command buffer before them, and the lists of the copy queue share one. In that one a copy whose bytes overlap an earlier one gets a pass of its own after it. Everything is handed over as soon as the game could notice: when another queue or a picture needs it, or when it waits for a fence or keeps asking for its value.
- **Direct3D 12 buffers that only the GPU writes** (`w64/d3d12_lots.h`) are cut from Metal buffers of 32 MB. Each was a heap of its own of at least 192 KB, and 6,700 small ones took 1,650 MB for less than 500. Memory for root arguments is used again (`w64/d3d12_spare.h`). Such a buffer of 32 MB is in a file while there are addresses for it, and iOS does not count it then.
- **Large Direct3D 12 buffers have memory of their own** (`w64/d3d12_lots.h`, `w64/d3d12_park.h`): a shared 32 MB stays in memory for as long as one small mesh is in it, and a level that loads and unloads leaves gaps. So where no file is possible, a buffer of 64 KB or more lies in a range that has addresses for the GPU and no memory (a placement sparse buffer), and gets a heap of its own for its pages. That goes back to the system as soon as the buffer goes. What lies between two of them has no memory and reads as zeros.
    - While memory is short, one that nothing has used for some seconds moves to a file, as textures do, and comes back before the GPU reads it. Its address stays the same. What counts as a use: a table that the GPU sees, a typed view in one, a root argument, vertices, indices, the arguments of an indirect command, and copies. While a game loads, one leaves a moment after it was filled, but only above three quarters of the limit.
    - Commands that the GPU reads can hold the addresses of buffers, and then nobody can know which ones are used. As soon as a program makes a signature for such commands, all its buffers stay in memory. Their own memory still goes with them.
    - It works for every Direct3D 12 game with nothing to set or learn first. It needs iOS 26.4 or macOS 26.4, and before that buffers share as they did. `W64_LARGE_BUFFERS=0` turns it off. Drawing and computing from such a buffer takes as long as from an ordinary one.
    - In Lawn Mowing Simulator 2 on a Mac with the limits of an iPhone, the app took about 2,300 MB at the headquarters instead of 2,450, at the same frame rate. It has 365 MB of buffers there, and about 1,050 in a large contract.
- **Direct3D 12 clears of a part of a target** (`w64/d3d12_clear.h`): Metal clears whole targets only, so the part is drawn. Before, everything around it was lost, such as the other lights in a shadow atlas.
- **The processor's rounding mode** (`maths` in `w64/a64glue.c`): a function of ours that does maths needs the mode of the system, so a call changes it and changes it back, which takes longer than a short call. The functions of `kernel32`, DXGI, Direct3D 12 and a Direct3D 11 context only pass numbers on and leave it.
- **Direct3D 12 textures that Metal compresses** (`w64/d3d12.h`, `tdesc`): Metal compresses what is drawn into a texture unless a view of it may have another format. Only typeless ones are made that way now, as in Direct3D 11. A copy between textures of two such formats goes through a buffer (`thru12`). The log says `a texture of format … is viewed in another one` if a game does that with one that has a format.
- **Measuring graphics time**: with a frame rate limit the GPU lowers its clock when it has less to do, and a frame then takes as long as before. Compare time multiplied by the clock, or without a limit, and repeat each run in turns.
- **Typed views of buffers in Direct3D 12** (`w64/d3d12_views.h`): each part of a buffer that a shader reads as a typed view is an object of Metal. They used to stay as long as the buffer, 400,000 after ten minutes of Satisfactory. Now one goes when no descriptor has named it for some seconds.
- **Large descriptor heaps in Direct3D 12** (`w64/d3d12.h`, `place_slot`): a program may ask for a million descriptors and fill few, as Unreal does. Each finds out where it lies for the GPU when it is first used. Writing that into all of them took 80 MB.
- **Full screen in Direct3D 11 and 12** (`w64/fullscreen.h`): a game that takes the whole screen (`SetFullscreenState`) gets the size it chose, as on Windows. Its window, what it is told of the screen and the pointer all count in that size, and the picture keeps its shape, with bars where the app's window has another one. Before, only the picture changed, and the pointer was off. A game that makes its swap chain in full screen from the start still follows the app.
- **The sizes a game can choose** (`runtime/modes.h`): the **Highest Resolution** in the app's settings is the most, for Direct3D 9 to 12, DirectDraw and Windows' own calls alike. It offers 540 to 2160 lines, as far as the screen has them, and **Native**, the screen's own. Direct3D 10 to 12 are told the usual heights that fit, in the shape of the app's window and in 16:9. Direct3D 9, DirectDraw and `EnumDisplaySettings` are told the usual sizes that old programs know, up to 1024 x 768 whatever was chosen, and all but DirectDraw the screen's own too. With **Auto** the list ends at 1080 lines (1200 for the old ones), because some old programs have no room for more, and an iPhone or iPad offers a 64-bit game what it has at that moment.
- **When a new resolution takes effect**: a 64-bit game may follow at once. One that goes on drawing in the old size keeps it until it starts again. A 32-bit game is told the size of the screen when it starts: the shape nearest to the device's, with the chosen number of lines. The settings say which of these it is, and **The Game Draws** has the size of its picture now: a game with a resolution of its own can draw less than the highest. **Auto** moves between 480 and 900 lines for 64-bit games, on a Mac up to 1080. A game may also need the new size chosen in its own settings.
- **Memory of Direct3D 11 objects**: a game can have 100,000 buffers and views, so the runtime's record of one is 512 bytes, and what only some kinds need lies behind it (`mk`). At 5 KB each they took half a gigabyte in Halo: Reach. A game is told that half of the memory is for graphics, whichever way it asks: half of the limit where iOS sets one, else half of the machine's.
- **What a game is told of memory** (`w64_memory_now` in `w64/k32.c`): how much is left and how much the game itself holds are measured, not assumed. Its own share is the footprint that Activity Monitor shows, so graphics count. The Direct3D graphics budget falls when other apps leave less.
- **What Direct3D 12 memory is used for**: the log has a line `d3d12: memory:` with the size and number of buffers, upload and readback buffers, textures the game draws into and other textures, and what Metal counts in all. It comes every minute, or when the sum changes by 128 MB.
- **Addresses can run out before memory does**: on an iPhone all of an app has to fit in a few GB of addresses. The log has a line `perf: addresses:` beside `perf: memory:`, with what is free, the largest free part, how much of it lies in small parts, and what uses the rest (files, the program's own reservations, its threads' stacks, and other kinds by their number in `mach/vm_statistics.h`). Another thread looks at what is free, so that the game never waits for it. With less than 1 GB free, the end of a program's large reservations that it never used is given back, and taken again when the program gets there; a line `vm: … are given back` says how much (`tests/ios/test_few_addresses64.py`). What is free also falls apart into small pieces while a game runs, so up to 512 MB in one piece are kept aside when it starts, for a block that has no room elsewhere (`w64_spare_take` in `w64/disk_memory.c`): Satisfactory had 2.4 GB free, and stopped because no piece had 153 MB. A reservation gets a part of it too, and what the program does not keep of that goes back: Lawn Mowing Simulator 2 closed when it loaded a level and asked for 127 MB, with 414 MB of that piece unused. What iOS got of the piece is kept aside again once it is free. With less than 384 MB free they are given back. A build puts the modules of a game 48 MB apart, and no large block fits between small ones, so the usual stacks of threads and other blocks that fit go there (`w64_find_gaps` in `w64/a64glue.c`, `w64_gap_take` in `w64/disk_memory.c`). Unity wants each of its blocks on a boundary of 32 MB, and asks for 32 MB more to find one. After a program did this eight times, such a request gets what it will keep, where a block was let go or between two modules (`va_home` in `w64/k32.c`): before, a place of 32 MB was too small for the next block, and each one took a part of the largest. With an iPad's limits on a Mac, the largest free part in the first scene of that game's career is 345 MB instead of 149. When iOS refuses a texture, buffer or heap, `w64_make_room` gives it what the program never used and then a part of that piece, and asks again: Unreal closes with "Out of video memory" after one refusal. What was given back of a reservation is not for that: only what the program does not see is put there, never memory that it asks for: a program may tell its own blocks by their address, and Unreal takes every object inside its 512 MB reservation for one that is never deleted (`w64_lend` in `w64/disk_memory.h`). A thread that names no size has what the program's header says and 1 MB more, from 2 to 8 MB (`a64_stack_of` in `w64/a64glue.c`); of one with more than 3 MB, the part that it never reached is given back as well. With no room anywhere, a stack comes out of what is kept aside: a program ends when it is refused one. The fault tables of a game's code stay in its library's file, and only a memory fault reads them (`tests/ios/test_rows64.py`). Small blocks are cut from files of 64 MB, and from files of 32 or 16 MB when no free part takes a larger one. The line `perf: files:` says what the files are that hold a program's memory, and how much of them is free. When the system refuses a Direct3D 12 buffer or texture, a stack or `VirtualAlloc`, a line `vm: … was refused` gives the same with the memory in use. A thread's stack goes when the thread ends (`tests/ios/test_thread_stacks64.py`). `kind 87` is what iOS sets up for network connections. A listener of Apple's Network framework takes about 75 MB for every network interface, for good, so `ios/Nearby.m` leaves out cellular data, VPNs and cables with nothing on them (`here_only` in `ios/NearbyWire.h`): it was 1,404 MB on an iPhone.
- **Short vertex buffers**: what a vertex reads past the end of a buffer, or from a slot that the program left empty, is zero, as in Windows. Metal gives whatever lies behind the buffer, or what the draw before had in that slot. The log names the first few (`may read ... bytes of vertices`).
- **Recording frames** (`w64/d3d11_record.h`): `tools/record_frames.py <app container>` asks a running game for 40 frames and compares them. It needs NumPy. For each frame that differs, it names the first pass that did and what its draws had that was different. Hold the camera still meanwhile. On a device, put a file `record` with the number of frames in `DAISY Logs`, copy the `Recording` folder back and use `--read`. A recording is game data, so keep it out of Git. It also looks at every constant again when the GPU is done with it, and lists those that changed after their draw. For the buffers that a pass read, `draws.txt` has lines that begin with `b`: the frame, the pass, the buffer, its length and a hash of its first 4 MB. What is in the smaller ones, up to 256 KB, is kept in `data.bin`. The tool does not compare these yet. They tell which buffer of a compute shader was different when every draw was the same.
- **Recording frames of Direct3D 12** (`w64/d3d12_record.h`): for something that is drawn wrong on one device. In the game, open the settings and choose **Diagnostics > Record a Frame**, or put the file `record` in `DAISY Logs` as above. Two frames are taken apart: after each render pass and dispatch, `Recording/steps.txt` says how many of the numbers it wrote are not a number or infinite and how much is black, and `steps.bin` has a small picture. The log names the first steps with broken numbers. `tools/read_steps.py <Recording folder> --out <folder>` shows them; it needs NumPy. Volumes, buffers and whole-number formats are left out. The stencil of a depth target is a step of its own, in slot 9. With `W64_NAMES=1` every encoder has the name of its first pipeline, for Instruments and Xcode. With `W64_NAMES=3` every pipeline that draws also gets an encoder of its own, which shows what each costs on the GPU. The game is slower with it.
- **Numbers that are too large for a texture**: Direct3D stores the largest number of the format, 65504 in a half float. Metal does that on a Mac by itself, but on iOS it stores infinity, and what is later worked out from it can be not a number: black shapes with hard edges, on an iPhone or iPad only. The shaders of a build ask for Direct3D's rounding: 12 (`tools/msc12/target_os.c`), 11 (`tools/build_dx11lib.py`) and 9 (`tools/ios_shaderlib.py`). A Direct3D 9 or 11 shader that the device makes itself, because no build found it, gets a step at its end that does the same (`runtime/small_formats.h`). It works only where the target has a small format, so a texture of 32-bit numbers keeps large ones. Two kinds still round as iOS does: Direct3D 12 shaders made on the device, which are off by default, and what a Direct3D 11 pixel shader made there writes to a storage texture.
- **Raw input**: `WM_INPUT` goes to the window that the game registers for it, which may be a hidden one with its own thread.
- **DirectInput mouse** (`w64/dinput.c`): `GetDeviceState` gives a 64-bit game the movement and the wheel since it last asked. `GetDeviceData` still has no events.
- **A failure on the GPU**: Metal turns away everything that a queue is given after a job of it failed, so the picture would stand still for good. Direct3D 11 goes on in a new queue, at most 20 times in a run. The log says `d3d11: GPU error`, and names the pass, its targets and the shaders it drew with.
- **Deferred contexts** (`w64/d3d11_deferred.h`): Direct3D 11 command lists recorded on other threads are kept and played back in the order the program gives them. `CheckFeatureSupport` says so. A program that hears of no command lists shifts the data of a partial `UpdateSubresource` to make up for a fault in Windows that is not here, and then every part of a buffer holds the data of the first.
- **Private data** (`w64/private_data.h`): what a game puts on a Direct3D 11, Direct3D 12 or DXGI object with `SetPrivateData` stays there until the object goes. Halo: Reach finds its staging textures this way.
- **The rest** (`w64/engines.c`, `w64/gap.c`): thread pool work and timers, process and module lists, text and address helpers. `ReadFileEx` and `WriteFileEx` do their work at once and call the program back in its next alertable wait.

A program can load a library by its path while it runs, and the build cannot see that in the import tables. Name such a library yourself, such as the Bink plug-in of an Unreal game. The log says `missing <library>!<function>` for each function that a library wants and Transplant lacks. The program stops only when it calls one.

## Scope & License

- **32-bit Windows (`x86` → `arm64`):** Supported end-to-end via `pe2mac/lift_a64.py`, `ios/`, and `tools/build_ios.py` (including Keychain-backed `--provision-steam` and `--prepare-wifi`).
- **64-bit Windows (`PE32+` / `w64` → `arm64`):** Supported end-to-end in `tools/build_ios.py` (`--sdk iphoneos | iphonesimulator | both`) via `pe2mac/lift_a64.py`, `tools/a64thunks.py`, iOS-ported `w64/`, and `ios/AppHost64.m` (D3D9/D3D11/D3D12, GDI/GDI+, WASAPI/WinMM, XInput), with Keychain-backed Steam ownership verification through `--steam account`. Desktop OpenGL (WGL) is not supported yet. A Unity game runs on an iPhone at the default module addresses ([results](../games/README.md)).
- **License:** Inherited from upstream DAISY (**PolyForm Noncommercial 1.0.0**). Personal/non-commercial use only; never redistribute game assets or bypass copy protection/DRM. SteamStub unpacking is only for games you own, after Steam confirms ownership.

### Keeping game files out of the app

Large games are slow to sign and install on every rebuild. `--external-data` leaves the game folder out of the app, for PE32
and PE32+ alike, and `--game-zip` writes the zip the app takes them from.

```bash
# First build: the slim IPA and the game zip.
python3 tools/build_ios.py /path/to/game build/MyGame-1 MyGame.exe --auto --name MyGame --bundle-id local.daisy.MyGame \
  --external-data --game-zip build/MyGame-files.zip --ipa build/MyGame-1.ipa
# Later builds: the IPA only.
python3 tools/build_ios.py /path/to/game build/MyGame-2 MyGame.exe --auto --name MyGame --bundle-id local.daisy.MyGame \
  --external-data --build-number 2 --ipa build/MyGame-2.ipa
```

The app opens on its launcher, which asks for the game's files. It accepts a zip copied into the app's folder with Finder
(select the device, open **Files**, drop the zip on the app) or the Files app, and **Choose zip** opens anything else Files
can reach, such as a USB drive. **Choose folder** installs from an unpacked game folder.

**Play from the zip** on the launcher decides where the large files stay:

- **On** (the default for a new install): files over 1 MB stay in the zip, and the game reads them from there. Only the rest is
  unpacked. Nothing exists twice, but the zip must stay where it is, on the device or on its drive. This needs a zip from
  `--game-zip` or `tools/game_data.py`. One made by Finder compresses its files as a whole, so they are unpacked.
- **Off**: everything is installed and the zip is no longer needed. The app offers to delete one in its own folder. Until then
  the device needs room for both.

| Game | Installed | Zip | Unpacked beside it | Space used with the zip |
|---|---|---|---|---|
| L.A. Noire | 14.40 GB | 14.07 GB | 0.05 GB | 14.12 GB |
| Lawn Mowing Simulator | 19.00 GB | 11.31 GB | 0.60 GB | 11.91 GB |
| Hit & Run | 1.98 GB | 1.38 GB | 0.18 GB | 1.56 GB |

How much a zip saves depends on the game. L.A. Noire's archives are already compressed, so there is little left to gain. With the
zip on a drive, the device holds only the unpacked part.

The switch can be changed later. Turning it off copies the large files out of the zip and
checks them, and turning it on removes the installed copies. Files the game has changed are kept both ways.

With the zip on a drive, the launcher waits for the drive and names it. If the drive is unplugged during play, the game waits at
its next read under a **Reconnect** screen and goes on when the drive is back. In LiveContainer, where the system picker may
not work, put the zip in the game's own `Documents` folder.

#### Moving game files on the device

**Game Files** on a game's page in the Transplant app has **Move to a Folder or Drive**, and **Move Back to This iPhone** after that. The
game's code, its saves, its settings and everything it changed stay in the app. Only the large files move.

- A game that plays from a zip has that zip copied. For an unpacked game, the files above 1 MB that are as they were installed go in a new
  plain zip at the new place, and the game plays from it. Files that the game or a mod changed, programs and small files stay on the
  device. An unpacked game without large files has nothing to move.
- The copy is written under another name, read back from the disk past the cache and compared by SHA-256. Only then does the game use it,
  and only then does the old copy go. A zip that another game plays from too stays where it is.
- Free space is checked first. **Cancel** works until the switch. The screen stays on, because iOS stops the copy when the app is in the background for long.
- After a crash or an unplugged drive the original is still in use. `.daisy-move.plist` in the game's folder says how far a move was, and
  the app finishes it or takes away the unfinished copy when the drive is back.
- While the drive is away the game says **Not connected** and names it. Saves, backups and save sync go on without it, because they are in the app.
- A folder in iCloud Drive is refused: iOS can take files away from there to save space.
- The game only reads from the zip. What it writes goes to the app.

The app keeps a bookmark of the folder, so it finds the zip again after a restart. A zip chosen by itself with **Choose a Zip** can be read
but may not be deletable for the app after a move. The app then names it, so you can delete it in Files. In LiveContainer the system's
folder picker may not work, and moving needs it. The code is `ios/GameMove.m`, and `tests/ios/test_game_move.py` checks it with disk images.

#### Compression

`--game-zip` and `tools/game_data.py zip` compress each large file in blocks of 256 KB that can be read on their own, so the game
can jump around in a file and only the blocks it touches are unpacked. Nothing is lost: every block is unpacked again and
compared with the file as the zip is written.

It works the same for any game. Each block is tried with 24 reversible ways of arranging its bytes, for things like sound samples,
vertices, textures and tables, and keeps the one that LZFSE packs smallest. A block or file that does not shrink is stored as it
is. The format is in `ios/zip_blocks.h`, and it needs only Apple's own `libcompression`.

A compressed file is a stored entry named `<file>.daisyz`. Apps built before this format cannot read those, but newer apps
still take older zips. `tools/game_data.py unzip <game.zip> <newdir>` turns such a zip back into the game folder, with
the dates that a zip keeps, to two seconds. Do not unzip and zip it again with another tool. The Transplant app can
[keep only the zip](WINDOWS-GAME-PORTING.md#keep-only-the-compressed-zip) and unzip it with the exact dates.

`--plain-zip`, or `tools/game_data.py zip --plain`, stores the large files as they are. That zip is quicker to write and any zip
program opens it, but it can be as large as the game. The app plays from it in the same way.

When some files of a game change, a build makes a new zip but compresses only those. `--last-game-zip` of `tools/build_ios.py`, or
`--last` of `tools/game_data.py zip`, names the older zip, and builds from the Transplant app give it themselves, for Mac, iPhone and iPad.

- A file counts as the same when its contents are, whatever its date. The build has the SHA-256 of every file already, and a file in
  blocks has the one it was made from in its header. Any other file is read out of the old zip to compare it.
- The old zip is only read, never changed. The new one starts as an APFS clone, which takes no time or space. New files go
  at its end, and its list is written again. On a disk without clones the entries are copied.
- Files that are no longer listed stay in a clone as unused parts, and the app skips those. Above 10% of the zip the files are
  copied one after another instead, which leaves nothing unused and still compresses nothing again.
- Everything that was written is read back, and the whole list is compared with the game folder. The blocks of the files that
  were kept are not read again here. The app checks each block as it uses it. If anything is wrong with the old zip or the new one, all files are
  compressed again.
- One changed byte in a large file means that this whole file is compressed again.

Left 4 Dead, 6.3 GB in 16,586 files, took 6 seconds on a Mac with 18 cores with two files changed. Sending a new zip to a device still sends all of it.

That Mac packs about 140 MB of game files per second. One core unpacks 870 to 2000 MB/s, at most 0.4 ms for a
block. Hit & Run's first level loads in about 11 seconds on that Mac, from a compressed or an uncompressed zip. Speed and heat on
an iPhone are not measured yet.

#### How it works

`ios/game_import.m` leaves an empty placeholder with the right size and date for each file that stays, so
listings, sizes, renaming and deleting work as usual. `runtime/ZipFS.h` sends the runtime's opens and reads to
`ios/zip_stream.m`, which reads from the zip, unpacks blocks and asks the system to read ahead. A file the game opens for writing, maps into
memory, or hands to the system as a movie, font or picture is unpacked first, once. The log says so with `DAISY Zip:`.

`--launcher-art cover.jpg` puts a cover on the launcher, and the screen takes its color from it. Without one it shows the app
icon. Keep covers out of Git.

- `GameFiles.plist` in the app lists every path, size and SHA-256. Only listed files are installed, each after its hash
  matches. An extra top folder and unrelated files are ignored. Zips may be stored, deflated or in blocks, with ZIP64.
- Translated code matches one exact EXE and DLL set. A different version is named and refused, and the port has to be rebuilt
  from it.
- Files live in `Application Support/<name>/data`. They survive updates that keep the bundle ID, signing team and `--name`.
  Deleting the app deletes them and the saves.
- When a rebuild changes some game files, the app asks for those only. The full zip or one holding just the changed files
  works. Files the program has written to are kept.
- Installing a slim build over a full one checks the copy already there and uses it, so no import is needed.

`tools/game_data.py zip <gamedir> <new.zip>` makes the zip separately. The IPA still contains the program's translated code
and the zip contains the game, so both stay private.

### Many games in one app

`tools/build_library.py` makes one Transplant app without a game, and packages of games that the app takes in later. This is an experiment. It takes 32-bit and 64-bit games, 32-bit games with a launcher of their own, and the `--steam` choices that an app of the game's own has (`game` is for 32-bit games only).

```bash
py=/Applications/DAISY.app/Contents/Resources/py/arm64/bin/python3
"$py" -I -B tools/build_library.py app build/library --ipa Transplant.ipa
"$py" -I -B tools/build_library.py game <folder made by build_ios.py> "My Game.transplant"
```

The Transplant app on the Mac makes this IPA too: press the iPhone button above the library, or choose **File > Get Transplant for iPhone and iPad** (`tools/port_setup.py phone-app`). It is made from the tools in that app, so it takes the packages that are built there, and the app says when a newer one can be made. The IPAs go in `iPhone and iPad App` in the Transplant folder, each with its symbols. They are unsigned.

The first time the app opens, it says what it does and lists three steps: pair a Mac, add the certificate, get a game. Each ticks itself off when it is done, and **Settings > Help** shows them again. It explains why it looks for devices before iOS asks for the local network. In a simulator, `SIMCTL_CHILD_PE2_ONBOARD=welcome|steps|empty|firstgame` opens one of these screens, and `PE2_ONBOARD_DONE=0` to `3` says how many steps are done.

The Mac app makes the package as well: pick **iPhone and iPad** and press Build (`tools/port_setup.py build <port folder> --for library`). It goes in the game's `packages` folder, and a new build replaces it. Unless the game's files are set to be inside, they stay in their own zip. A new build of the game then changes only the small package.

The first IPA is signed by the sideloader, as any other. The packages are unsigned. In the app, the person adds the certificate that Transplant was signed with (a `.p12` file and its password) and then the packages. Both can be chosen with the file picker or put in Transplant's folder in Files, which also works in LiveContainer. The app keeps the key in the device's keychain, signs `game.dylib`, and `GuestLauncher.dylib` if there is one, with it (`ios/GameSign.m`) and loads it when the game is chosen.

- **Get from SideStore** asks SideStore for its certificate, also the SideStore inside LiveContainer (`askSideStore`, `ios/LibraryUI.m`). SideStore asks the person, then opens `transplant-library://certificate` with the `.p12` and its password. The app takes that only within ten minutes of asking, and never logs the link. It helps only when Transplant was signed with SideStore's certificate. An app that SideInstaller signed with its own needs the file from **Export** on SideInstaller's Certificates page. The button is not there inside LiveContainer, where the answer could not come back.
- SideStore writes its `.p12` without encryption or a checksum, whatever password it shows, and `SecPKCS12Import` refuses such a file with -26275. The app reads those itself (`openPlain`, `ios/GameSign.m`) and checks that the key fits the certificate. Anyone who has such a file can use the key in it, so do not share it. `tests/ios/certificate.sh` tries both kinds in a simulator's keychain.
- iOS loads a library only when its team is the app's, so the app refuses a certificate of another team. It has to be a development certificate that the device accepts.
- iOS also looks for a provisioning profile that fits the name a library is signed under. A free account's profile is for one app ID, so every game is signed under Transplant's own app ID. With a game's own name, an iPad refused it with `code signature invalid` (errno 1), and `amfid` logged a non-matching `application-identifier`. The app reads that ID from its program, not from `engine.dylib`, which a sideloader signs under a name of its own. The log says it: `Transplant signing: <game>, as <app ID>`.
- Apple does not support loading code from outside the app. A later iOS can end this.
- The touch controls come from a [profile](#control-profiles): Global for every game, until one has something else. Launch options, resolution, frame rate and playing from the zip belong to each game. The kind of touch input comes from its package.
- Game files and saves are in `Application Support/Games/<bundle ID>`, apart from the package in `Application Support/Library`. Removing a game keeps them.
- The runtime runs one game in a process. **Back to Library** in a game's settings pauses the game and shows the library over it, and the game's button there says Resume. Another game needs a new process, so the app restarts itself: it asks iOS for its own link (`transplant-library:`) a few times and ends on the first answer, and iOS starts it for the next one (`reopen`, `ios/LibraryUI.m`). The app asks the player first only when a paused game could lose something. In the simulator of iOS 27.2 this took a third of a second. It has not been tried on a device. In LiveContainer, and wherever iOS does not start it again, the app closes and the game starts when the player opens it.
- A 64-bit game, and one that its launcher has started, cannot start twice in a process. The app restarts to play it again.
- The app has both runtimes. The one for 64-bit games is one object with a single name, `daisy_engine64` (`ios/Engine64.h`, `engine64` in `tools/build_library.py`), because the two define many of the same names. It holds the addresses of 64-bit games from the start of the app, and lets them go when a 32-bit game starts. On an iPhone that is nearly every free address, and iOS maps a library twice while it loads it. So the app gives back twice the library's size and 64 MB while it signs or loads one, at `0x7118000000`: above the only 4 GB window a 32-bit game can have there, and below the modules (`w64/places.h`). The 1.8 GB under that stay free for the app itself. Before that, adding a game of 59,000 files ended the app with `unable to allocate memory for length (1747)` while it used 29 MB. Without that a game did not load, with `vm_allocate(size=...) failed with result=3`. The first 2.6 GB of the window are taken before everything else and given to the 32-bit game as they are. With all 4 GB taken and 384 MB for the app, Transplant closed on an iPhone while it started. A start that does not reach the screen leaves a file, and the next one holds nothing, so the app opens. The log says at the start what is kept and what is free. Without that the app's own memory went into it, and a game started later closed with `cannot map the 4 GB guest window` (Left 4 Dead 2 on an iPhone, December 26, 2026). `tests/ios/test_places64.py` has an address space as full as an iPhone's; a simulator has far more room and shows nothing of this, unless `FEW=1 tests/ios/library.sh` takes it away.
- A 64-bit game asks for the size of the screen as it starts, so it waits until the app has turned to landscape. A Mac build of the app has no 64-bit runtime.
- A game that brings its own `steam_api.dll` uses that one, and the log says so. The app's functions of the same name are left out for it (`runtime/loader.c`).
- A paused game waits where it presents a frame (`daisy_hold`, `runtime/Background.h`), and its sound outputs pause. That covers Direct3D 9 and 11. A game that draws another way, or works on in another thread, can go on while the library shows.
- `ios/LibraryUI.m` has the screens and `ios/Library.m` what is behind them. A row that says "Not ready yet" is a placeholder: saves in iCloud. Sample games show every state a game can be in. They do not run.
- The screens use the system's own parts: a navigation bar, sheets, alerts and menus. `ios/Glass.h` has the Liquid Glass, with a blur in its place before iOS 26. Glass is for buttons and bars, not for lists. What lies over a running game has none, because glass there costs the game frames.
- On an iPhone Duo that is bent, the shelf and a game's page keep words, buttons and covers off the fold (`daisy_fold`). Lay out from the view's own bounds and from each edge of its safe area, since the bar can stand at one side.
- A game's page has everything that a single-game app has on its launch screen (`ios/Launcher.m`, which the library no longer shows): **Launch Options**, **Mods**, **Game Files** and one start without mods. A game reads these as it starts, so they are locked while it is open. The page then says so, offers **Close Game**, and the settings inside the game show the same rows with a lock. **Picture** has the frame rate and the resolution of this game, and **Performance** the FPS counter, Performance Details and the Metal HUD, which are the same for all games. They come first on the page, and while the game runs they are changed from inside it, like the touch controls.
- A game without a picture gets one drawn from its name. The person can choose another from Photos or Files. With a paired device nearby and the library open on both, covers are the same: one that is chosen or taken away on either side is on the other within about a second, also for a game that was just added. The later choice wins. A connection stays open for this (`covers` in `ios/Nearby.h`), so both apps have to be of a version that knows it.
- **Rename** on a game's page, or in the Mac app's Game menu, changes what a game is called in the library, in its settings and on the Mac. It goes to the other devices as a cover does, and the later name wins. An empty name in the Mac app, or **Use Original Name**, is the first one again. Only the shown name changes: the package, the app ID, the names of builds and zips, and the folder with the saves keep the name the game was set up with. An app of a single game, on a device or a Mac, keeps that name too, because its saves are in a folder of that name.
- A game controller works in every screen of the app (`ios/PadMenu.m`), as do the arrow keys, Return and Escape. In a game, hold View and Menu together for the settings. An alert shows the chosen answer in color. For a finger, a choice that belongs to a row is a menu at that row; a controller gets an alert. The system's file and photo choosers and the password question need touch. In a simulator, `PE2_PAD` names a file with the held buttons as a hexadecimal mask of `DaisyPress`; the game does not see them.
- A package fits the version of the runtime headers it was made with. The app compares `TransplantABI` and refuses others, except the older versions that `runtime/library_version.json` lists because their packages still run. After an edit of one of those headers, update that file: it says how, and `tests/ios/test_package_version.py` fails until then. `build_library.py game` makes a new package from an existing build without translating it again, unless a header of translated code changed.
- An iPhone has about 5 GB of addresses, and iOS maps a library twice while it loads. So `build_library.py game` leaves the names of functions and the unwind tables out of `game.dylib`, and puts the images of a 64-bit game's modules in `modules.img` beside it. The app maps those from the file, so they take memory only where the program writes. Satisfactory's code went from 2.26 GB to 1.38 GB. The version of such a package ends in `-img1`, which an app from before refuses. For a crash report, `build_library.py names <build folder> <new.dylib>` makes the same code with the names of its functions.
- What the converter cannot do as an app of its own does not work here either: a 64-bit launcher, a 64-bit game with a launcher, and a .NET launcher.

`tests/ios/library.sh` builds four small games and runs all in one app: two plain 32-bit ones, one with its own launcher and `steam_api.dll`, and a 64-bit Direct3D 11 one with its shaders in the package. Then it changes games with a controller and expects the app to come back by itself. No certificate that iOS accepts can be tested on a Mac or a simulator. On an iPad with a free account's certificate, a 32-bit game was signed on the device and ran at 60 fps (December 25, 2026). All four ran on an iPhone Duo with iOS 27.3 the same day, installed with SideInstaller, the one with a launcher and the 64-bit one too. Left 4 Dead, which starts through its launcher, Left 4 Dead 2 and Farming Simulator 19 have started from the library on an iPhone with iOS 27.3 (December 26, 2026). **Get from SideStore** has been tried only in the simulator, against a stand-in that answers as SideStore does.

#### Engine updates

The app needs an IPA once. After that, nearly everything in it is updated from the Mac, over the air and without a new IPA: the runtimes, the renderer, the library with its screens, and what receives files.

- `Transplant.app/Transplant` is a starter of 70 KB (`ios/Starter.m`). All else is one library, the engine (`Frameworks/engine.dylib`). An update is the same library in a `.transplantengine` file, about 2.5 MB: a zip with `engine.dylib` and an `Info.plist` that says its version, when it was made, which starter it needs and which packages it runs.
- The device signs it with the person's certificate, as it does a game, and keeps it in `Application Support/Engine/Now`. The starter takes whichever was made later, the update or the engine in the app. So a newer IPA wins over an older update, and the same IPA installed again, to renew its signature, keeps it.
- **When an update does not run,** the engine in the app does. That is so when its file is damaged, when iOS does not load it, and when two starts in a row ended before its library or a game was on the screen for a second. The app says so once, the Mac shows why, and does not send that update again by itself. A certificate that was replaced makes the app sign it again.
- **When it takes over:** the app starts again by itself (`renewEngine`, `ios/LibraryUI.m`), but not while a game is open or paused, a file or a save is on its way, or a page is open. In LiveContainer, and wherever iOS does not open it again, the app asks to be closed and opened.
- Saves, games and settings are not part of the engine and stay as they are.
- **Send** in the Mac app looks at the device first. If its engine is older than what this Mac's tools make, the engine goes first, made on the spot if need be, and then the game. Games on the device that would not run on the new engine go along when this Mac has a package that does; others are named, to be built again. An engine that the game being sent does not fit stays here. **Update** on the device's page sends all that is newer.
- **A new IPA is needed** when the starter changes in a way that an engine depends on (`STARTER` in `tools/build_library.py`), and the Mac says so. The icon, the texts of iOS's questions, file types, the lowest iOS version and the shaders in the app come only with an IPA too. Nothing depends on them, so the Mac only mentions it.
- An update can be added by hand: put the file in Transplant's folder, then open **Add a Game**.
- The Mac Catalyst app is not split. An app from before this has no starter and has to be installed once more.

`tests/ios/test_engine_update.py` runs the starter with good, damaged, old and misfit updates. `tests/ios/nearby.sh` sends one before a game. In the simulator, `tests/ios/library.sh` has the app take an update, start again by itself, run a 32-bit and a 64-bit game on it, and go back when it is damaged. On a real iPad three updates in a row were signed on the device, loaded and ran a 64-bit game (January 1, 2027). What happens when the app itself is signed again after an update has not been tried there.

#### Saves

**Saves and Backups** on a game's page backs up, restores and deletes what the game wrote (`ios/Saves.m`). There are no rules for single games. A backup has every file in the game's Windows folders that did not come with it, or that it changed: saves, settings and the registry, wherever the game puts them. `.daisy-import.plist` and `.daisy-seed.plist` tell which files came with the game. Programs (`.exe`, `.dll`) and mods are left out.

A backup is an ordinary zip in `Documents/Saves`, named after the game and the time. Its first entry, `Transplant Save.json`, names the game and the files. Paired devices keep saves the same by themselves (below). To move one to a device that is not paired, choose **Send**, then AirDrop, and open the zip with Transplant on the other device. The game has to be in the library there, with its files added. The zip can also be put into that folder with the Files app.

- A backup restores only to the game it is from, by bundle ID. All of it is unpacked and checked before a file of the game is touched. Only files that its list names are written, never a program and never Transplant's own notes.
- Before a restore or a removal Transplant backs up what is there. It keeps the last three of those for each game.
- Files that came with the game and that it changed go back to the original when saves are deleted, from the package or from the zip the game plays from. If neither has them, they stay, and the app says how many.
- All of this is locked while the game is open. A backup that arrives during play pauses the game and is kept for later.
- One backup holds up to 4 GB and 60,000 files. Backups are not made on their own as you play.

`tests/ios/test_saves.py` has the zip, a restore into another copy of the game, and damaged and hostile backups. In the simulator of iOS 27.2, backups of a 32-bit game, a 64-bit one and one played from its zip were deleted or moved to a fresh install and restored, and the 32-bit games showed the restored score (December 26, 2026). AirDrop between two devices has not been tried.

#### The same saves on every device

Paired iPhones, iPads and Macs keep the saves and the launch options of a game the same, for the games that are on both. It happens while Transplant's library is open on both devices and they are near each other. Nobody has to press anything unless a game was played on both.

- **Pair two devices:** open **Settings > Your Devices** on both. Each shows the other. Tap it on one, check that both show the same six digits, and confirm on both. A Mac pairs from its own app, below. Every device's page has a switch for syncing with it, **Send a Game** and **Forget**.
- **Which save is later** is not decided by clocks. Each device counts the times it changed a game's saves, and a copy carries the counts that went into it (`ios/SaveSync.h`). A copy that was played on from another one replaces that one. The replaced one becomes a backup first; the last three of those stay.
- **Played on both** since they last had the same saves: nothing moves. The game shows **Choose saves**, with the time and size of both, and asks before it starts. The person can also play and choose later. The saves that are not chosen are kept as a backup that is never cleaned up.
- The saves of a game that is open are left alone until it is closed. If newer ones wait on another device, or are on their way, the app says so before the game starts.
- Saves that were deleted on one device are not deleted on the others, and do not come back by themselves. A backup that is restored goes on as the latest.
- Any device passes saves on, also one whose copy of the game has no files yet, or a Mac. So an iPhone and an iPad that are never open together stay the same through the Mac. That copy is in `Application Support/Transplant/Synced Saves` on the Mac.
- **On a Mac** the game that was built for this Mac takes part when the person turns on **Sync the saves of the game on this Mac** in its settings. It is off at first because its saves belong to another app, and macOS can ask whether Transplant may read them. If macOS says no, those saves are left as they are and the page says so. Backups are in `Application Support/Transplant/Save Backups`.
- **Launch options:** the last change wins on all devices. A device uses them the next time the game starts. The game on the Mac gets them when Transplant opens it.
- Frame rate, resolution and controls stay with each device. A game that keeps its graphics settings among its saves takes them along.

**Without a network.** Two devices do not need a router or the internet: they connect directly over Apple's peer-to-peer Wi-Fi, as AirDrop does. Wi-Fi has to be on, but does not have to be joined to a network. The Mac app does this while a device's page is open, and otherwise only looks on its network, because peer-to-peer Wi-Fi slows the Mac's own connection.

**Send a game from an iPhone or iPad.** **Send to Another Device** on a game's page sends its package and the zip it is played from. It can be paused and goes on after a lost connection, as below. A game whose files were unpacked on the device has no zip, so only the package goes and the app says that the files have to be added there. Send games only to your own devices: a build can hold the Steam account it was made with.

`ios/SyncLink.h` has the protocol. The Mac app is built with the same files (`app/transplant/Engine.h`), so both decide alike. `tests/ios/test_save_sync.py` has the rules, in fixed and random orders, with the app ended or the disk full in the middle. `tests/ios/test_sync_devices.py` runs two or three devices as separate programs that pair, sync, lose the connection and send a game. In simulators of an iPhone and an iPad with iOS 27.2, the app paired, synced, asked about two saves and sent a game, and the Mac app synced with the iPhone, and through it with the iPad (December 26, 2026). None of this has been tried between real devices, nor has the link without a network.

#### Sending games from the Mac

The Mac app sends packages, game zips and [updates of Transplant itself](#engine-updates) to a paired iPhone or iPad. To pair, press **+** next to **Devices** at the bottom of the Mac app's sidebar, and on the device open **Settings > Your Devices**. Press Pair on the Mac, check that both show the same six digits, and confirm on both. After that, the device only has to have its library open. Choose it under Devices to send any game that is built, or choose **Send** in a game's page. The device shows a card with how far it is and how long it takes, where the person can also pause or stop it. An added zip becomes the one the game is played from. A zip that the device already has is not sent again.

- The two find each other with Bonjour, on a shared network or directly over Apple's peer-to-peer Wi-Fi, as AirDrop does. iOS has no Wi-Fi Direct. Both ask once for access to the local network.
- Pairing is an ECDH exchange. The Mac commits to its key before it sees the device's, and the digits come from the result, so someone in between has one try in a million. The connections after it use TLS 1.2 with the key that came out of it. That has no forward secrecy: someone who records a transfer and later takes the key can read it.
- The device keeps the key in its keychain, or in a protected file where its signature gives it no keychain. The Mac keeps it in `Application Support/Transplant`, readable by its user only. Either side can forget the other; forget it on both.
- The IPA of Transplant is saved in the app's folder in Files, in place of the one sent before. iOS lets no app install it from there: **Install…** hands it to a tool that can, such as SideStore. A Transplant from before this feature has to be updated another way once.
- A device takes only `.transplant`, `.transplantengine`, `.zip` and `.ipa` files with plain names, checks the size, the free space and the SHA-256, and refuses anything for a game that is being played. Parts that nobody came back for go after a week.
- A file is never in memory as a whole, on either side: 40 GB took 14 MB on the Mac and 28 MB on the device's side. The Mac sends the SHA-256 of every piece (16 MB in files up to 64 GB) with it. The device checks each piece as it comes and then notes it on the disk.
- So a transfer goes on by itself after a lost connection, a crash or a restart of either app, and at most one piece is sent again. Both sides have Pause. The Mac keeps what is left to send in `Application Support/Transplant/Sending.plist`.
- A file that is there in full is kept until its game has it. If adding it fails or ends the app, it is tried again without being sent. A game zip of the same size in the app's folder is read first and used if it is the same one.
- The device tells the Mac how much is free. The Mac shows about how much is left after a game, with the small files that are unpacked beside its zip.
- iOS stops a transfer when the app is in the background, so the device stays awake during one. A short look at another app is fine. Starting a game interrupts it too, and it goes on once the library is back.

**Sharing from an iPhone or iPad.** Transfer progress uses the covers already on the shelf. Keep game discovery and signature checks out of progress updates. Reading a game's signature needs only the names in its CodeDirectory and the small certificate and entitlement records. Copying every page hash during a progress update caused `NSAllocateMemoryPages` failures on iPhone. Run `"$py" -I -B tests/ios/share_ui.py <booted simulator UDID>` to check both sending screens over 1,000 updates. The signing probe in `tests/ios/library.sh` checks large directories and refuses truncated ones.

**Live log.** The device's page in the Mac app shows its log as it is written, also while a game runs. It is off until someone turns on **Settings > Your Devices > Live Log** on the device, and only paired Macs can read it. The device says there when one does. After a crash, open Transplant on the device again: the Mac gets the last lines of the run that ended, then the new one. Each run is kept as a file in `~/Library/Logs/Transplant` on the Mac, the last 30 of them. The first connection to a run that has gone on for long starts at its last 2 MB.

`ios/Nearby.h` describes the protocol, `app/transplant/Nearby.swift` is the Mac's side, and `tests/ios/nearby.sh` runs both against each other. `tests/ios/transfer.sh` ends either side in the middle, pauses, damages a piece, and sends 40 GB. The device's app was tried with a simulator on the same Mac. On an iPhone, an earlier version received Farming Simulator 19 and all 8.6 GB of Left 4 Dead 2, but ended while it added the second. The version that fixes this has not been tried on a device.

### Games that start through a launcher

Some Windows games come with a small program that shows settings or news and then starts the game's own EXE. A 32-bit build can have both:

```bash
python3 tools/build_ios.py <game folder> <new folder> bin/Game.exe --auto \
    --launcher Launcher.exe --launcher-auto --sdk iphoneos --build
```

The EXE is always the game. `--launcher` names the program that runs before it. List its DLLs with one `--launcher-dll` each, or let `--launcher-auto` find the ones it imports or names. If a launcher and its game have different DLLs of the same name in their own folders, each gets the one beside it.

The launcher runs first. When it asks Windows to start the game (`CreateProcess`, `ShellExecute`), the app notes the command line, the folder and the environment and returns handles as Windows does. When the launcher ends, the app stops what is left of it and starts the game with them. Options from `--args` follow the launcher's own on the command line. Files and registry values carry over. If the launcher waited for the game to end, the game also sees it as a running process with the process ID it had, as Windows would have it waiting; its memory is still refused. **Relaunch** after the game starts the game again, without the launcher.

One program runs at a time. The log says `unsupported` where a launcher expects more:

- It waits for the game to end, or gives it input and output handles. The wait fails at once; the launcher stays visible as a running process to the game while it runs.
- It reads or writes the game's memory, or starts a thread in it. That is refused.
- It stays open. The game starts when it closes, and after 10 seconds the app offers to close it.
- It starts any other program. That fails as if the file were not there, with the name in the log.

A 64-bit launcher, a 64-bit game with a launcher, and a .NET launcher are not supported, and the build says so. The launcher gets no Steam support from the app. Its windows are drawn by the same code as a game's, which knows few of the standard Windows controls, so some launchers show little. Leave out `--launcher` to start the game directly.

iOS does not let an app start a second process, and the runtime cannot be emptied for a second program. So the launcher has a copy of the runtime to itself, in `Frameworks/GuestLauncher.dylib`, and the game finds one that nothing has used. The two can have the same address. An iPhone has room for only one 4 GB guest window unless the app is signed with the extended address space. The launcher then runs in the game's window, before the game has used it. iOS does not let every mapping be replaced, so the launcher's image goes behind the alias of the game's. The app empties the window when the launcher ends, once none of its threads can write there any more, and the log says so. `PE2_ONE_WINDOW=1` does the same on a device with room for two. `ios/GuestHost.h` is where they meet, `runtime/process.inc` has the Windows side, and `tests/ios/launcher.sh catalyst` or a booted simulator's UDID plays it through with two small programs. On a Mac such an app has the entitlement `com.apple.security.cs.disable-library-validation`, because macOS otherwise refuses a library that is signed for that Mac only.

### Microsoft's libraries that a game lacks

A Windows installer often adds Microsoft's C++ libraries, which a copied game folder does not have. Pass each with `--runtime-dll /path/to/msvcp90.dll`. It is translated with the game and goes in the `Runtime` folder of the app, so the game folder and the zip stay as they are. The game's own copy wins when it has one. For `msvcr*.dll` the runtime has its own functions, and takes casts and C++ exceptions from `vcruntime140.dll`: add that one for a game that imports any `msvcr*.dll` it does not ship. `--auto` does so by itself when it finds DAISY's copy.

A game that imports `d3dx9_NN.dll` or `D3DCompiler_NN.dll` functions which `runtime/d3dx9.m` and `runtime/d3dx9_load.c` do not have needs Microsoft's own library, from the DirectX End-User Runtimes (June 2010). Without it, L.A. Noire crashes right after `D3DXCompileShader`. `d3dx9_43.dll` loads `D3DCompiler_43.dll` while it runs, so add both. A copy in the app or the game wins over the built-in functions.

`tools/ms_runtime.py` works out what a 32-bit game lacks and opens Microsoft's installers. The Transplant app uses it. `--runtime-dll` takes x64 libraries for a 64-bit game. Those become modules of the app like the game's own. [Which ones](#libraries-of-a-64-bit-game) is worked out in `tools/libraries64.py`.

### Windows Media videos

macOS and iOS do not decode WMV. When a 32-bit game plays such videos through `wmvcore.dll` (`WMCreateReader`), Transplant's Build makes H.264 copies of them with ffmpeg and puts the copies in the app's `Videos` folder. The game's own files stay as they are. The copies are kept in the port folder, so later builds reuse them. Without ffmpeg the build goes on, says how to install it, and the game runs without its videos.

From Terminal, `tools/movies.py <game folder> <folder>` makes the copies, and `tools/build_ios.py --video <copy.mp4>`, once for each, adds them. The app finds a copy by the start of the original file and its size, so a game may move or rename a video, or read it itself. `ios/WmvReader.m` is the reader. It does not hand out samples as they are stored, and there is no `WMCreateSyncReader` yet.

### Bundling Direct3D 9 shaders for PE32 on device and simulator

The iOS host can load a precompiled Metal library. If a Mac conversion has already recorded Direct3D 9 recipes, compile those recipes for the iOS SDK and include the resulting library in the Xcode project. The Metal toolchain must be installed in Xcode. Use the same minimum OS version for both steps.

```sh
python3 tools/ios_shaderlib.py /path/to/learn/d3d9 build/ios/shaders.metallib --min-ios 18.0
python3 tools/build_ios.py /path/to/game build/ios/MyGame MyGame.exe --auto \
  --name MyGame --device-family universal --min-ios 18.0 \
  --shader-library build/ios/shaders.metallib
```

Alternatively, pass `--shader-recipes /path/to/learn/d3d9` directly to `build_ios.py`. With `--sdk both` the tool compiles each library for its destination. A prebuilt `--shader-library` is for one SDK only. For standalone simulator compilation add `--sdk iphonesimulator` to `ios_shaderlib.py`.

PE32 uses bundled functions first, then attempts to compile missing programmable or fixed-function Metal variants in process. The first draw can stall. Failed variants can still skip a draw. A vertex shader that already writes everything the pixel shader reads uses its plain bundled function, whatever it is paired with.

Making a pipeline takes tens of milliseconds, even when both functions are bundled, and a shader the library lacks takes as long again. PE32 makes both in the background and leaves out the draws that need it until it is ready, so an object can appear a moment late but the game does not stop. This applies only to depth-tested draws into targets drawn every frame; others wait. PE32 also appends each pipeline it makes to `pipelines.cache` in the app's data folder, and keeps recipes for shaders the library lacked in `learn/d3d9` there. The next launch prepares them on background threads (`d3d: N of M pipelines ready`). A full-screen effect met for the first time ever can still hitch once. Both survive app updates and can be deleted safely.

Most games ship their shaders as compiled Direct3D 9 bytecode, so they can be read without playing:

```sh
python3 tools/find_d3d9_shaders.py /path/to/game work/shaders
```

The tool only reads the game. It finds bytecode by its shape in any file: stored as it is, in a ZIP, or in a zlib stream inside an archive of the game's own. It writes the same recipes a Mac app records, for `--shader-recipes`. In one 11 GB game it found 4,257 shaders in 24 seconds, among them 468 of the 469 programmable ones that a Mac session had recorded. It does not find bytecode packed another way (LZMA or LZX, for example), shaders the game makes as it runs, fixed-function shaders, or variants that depend on what is drawn (`_v` in the name).

The Mac app covers those. It keeps a recipe for every programmable shader the game loads, drawn or not. A build made by the Transplant app, or by `tools/port_setup.py`, puts both kinds in its library. A phone keeps only those it had to compile. `tools/ios_shaderlib.py` names a recipe that does not compile and leaves it out. It keeps what it compiled beside the library, in `<name>-air`, so the next build compiles only new ones.

Every five seconds the log gives the frame rate, the number of frames over 50 ms, and what the worst frame spent its time on: shaders, pipelines, texture and buffer uploads, waits for the GPU and screen, encoding draws, or other (game code). It also gives the part of other spent in file reads and idle (waits, sleeps and locks) and in loops that wait on the clock, and how long the thread was running on a CPU. A frame that ran much less than it lasted, without idling, was kept off the CPU by other threads or was waiting for memory. While the app is in the background the program waits at its next frame, because iOS refuses GPU work there.

These figures are for the thread that presents. In a game with a separate render thread, that thread may loop in memory until the main thread sends it work, and `game` counts that wait as work. The samples show it.

More lines describe the whole five seconds:

- `average frame` splits the usual frame the same way. `game` is what remains after everything measured, and `GPU busy` is the GPU's own time. PE32+ apps count file reads, idle and clock time as game.
- `per frame` counts render passes, uploads and textures made.
- `passes drew for` appears when frames took the GPU more than 8 ms. The render passes of one frame were timed, and the longest follow, each with its target, its draws and the pixel shaders it used most as `draws/primitives`. A shader's name is also its recipe's.
- `memory` gives what the program's textures, the copies kept for locking them and its buffers take, how many resources it released, and on iOS how much more the app may use before the system ends it. A log that stops without a crash report after low-memory notices points to that.

The program's last `Release` frees a D3D9 texture, surface, buffer or state block at the end of the frame, or when the device and state blocks no longer hold it. Buffers kept for reuse go after two seconds without use. `PE2_NOFREE=1` keeps everything, to tell whether a fault comes from a program that uses what it released. `tests/ios/release.m` covers this.

The performance monitor (below) adds what every thread did, and names the cause of each late frame.

A PE32 program that holds its frame rate by asking the clock over and over is given rests of a quarter of a millisecond between answers, so it does not keep a core at full speed for nothing. Only a loop that makes the same clock call from one place at least 100 times within microseconds, with no other call between and with unchanged registers, gets them. `all threads waited` in the average line gives the time spent in such loops, how many rests a frame had, and how late the threads woke from them, in milliseconds. **Rest Between Frames** in the settings sheet turns this off. On the Mac it is off unless `PE2_CLOCK_REST=1`.

A thread that waits for another one in a loop is given rests too, in PE32 and PE32+ programs. The translator marks a loop only when all it does is read memory and branch, and no round leaves anything to the next, so nothing but another thread's write can end it. The first 60 microseconds go on without giving up the core; after that the thread sleeps a tenth of a millisecond at a time. **Rest Waiting Threads** turns this off. On the Mac it is off unless `PE2_SPIN_REST=1`. `tests/pe32/spin.sh` covers it.

The PE32 program's first thread has the highest scheduling class, and `SetThreadPriority` moves its other threads between classes.

A draw sets only the state that differs from what its encoder already has, and sends only the shader constants the function can read. `tests/ios/draw_state.m` compares the pictures with and without that shortcut; `draw_state time` measures the CPU cost of 4,000 draws. Unlock copies the locked range of dynamic and managed buffers, and the whole buffer otherwise. On devices the GPU applies the base vertex; only the simulator rewrites indices.

To expand coverage, run the relevant scene on the Mac, rebuild the library and build the app again. Keep game data, recipes, Metal libraries, provisioning files and exported apps outside version control.

The optional `--asset-catalog /path/to/Assets.xcassets` flag adds an asset catalog with an AppIcon set. Use `--device-family universal` to target both iPhone and iPad. Translated code needs an A14 or M1 or newer (iPhone 12, iPad Air 4), and stops on older devices. Test physical memory limits, performance and input latency on hardware.

### Performance HUD and logs

Every generated app has these, whatever the game draws with. The settings sheet opens from the gear, which also appears in games that read no controller, once the first frame is shown.

- **FPS Counter** shows the frames presented through Direct3D 9, 11 or 12 or DirectDraw.
- **Performance Details** adds what limits the frame rate, frame time and its slowest 1%, the busiest thread's time, cores in use and their speed, GPU time, resolution, memory, heat, and a graph of the last 120 frames with marks at 16.7 and 33.3 ms.
- **Frame Rate** (Auto, 30, 40, 60, 120 or Uncapped) sets how many frames a second the game may draw. Auto takes the highest of 30, 40 and 60 that the device keeps up with: ten seconds below a rate bring it down, a quarter of a minute with room takes it up, and a rise that fails is tried again later and later (`daisy_next_rate`). 40 needs a 120 Hz screen. The log says `perf: frame rate: held at 30, was 60`. A few long frames, as after a load, and on a Mac the time behind another app do not count. A game's own limit still applies below it.
- **No animation of iOS over a game** (`ios/Ease.h`): while one runs, an iPhone shows the game's pictures at another beat. On an iPhone at 30 fps, every picture then stayed 41.7 ms instead of 33.3 for as long as the pad faded or a button grew back, although each was ready 70 ms before its turn. A control that is only set again, as a stick under a finger is, does not do that. So the controls fade and move in steps at the game's own rate (`daisy_ease`). The log says `perf: pictures: 8 came late, 8 of them were ready in time` when the screen and not the game was late. Of those that were not ready it says how long before their turn the game handed them over, and how long after it the GPU was done: with much time before, the GPU took too long; with little, the game did.
  - 120 needs a 120 Hz screen on an iPhone or iPad. So does 40, which shows every picture for three of that screen's: on a 60 Hz screen it becomes 30. Uncapped goes as high as that screen shows there. On a Mac it has no limit: the game draws on, and the pictures its screen has no time for are not shown (`noRoom`, `ios/PerfMonitor.m`). Each picture that is shown takes the next turn of the screen, and may be half a turn early (`daisy_picture_due`). Counted from the last one shown, a game with 127 fps on a 120 Hz screen had every second picture left out, and looked like 64. The game's own V-Sync does not hold it back either.
  - A game is told that the screen has 60 Hz, because some older ones run too fast at a higher rate. With 120 or Uncapped it is told the higher rate (`runtime/refresh.h`). Some games read it only when they start.
- **Draw First** is a test and off by default. Many games draw on a thread of their own, at the priority that Windows gives every thread, the same as their jobs. With the switch on, the thread that shows the pictures gets the class of the first thread (`takeTurn`, `ios/PerfMonitor.m`). One that the game itself put above or below the others keeps its place, and sound stays before all of them. It works at once, so the same scene can be compared with and without it: the log says `perf: drawing first: on`, and lists each thread with its priority.
- **Metal HUD** turns Apple's own HUD on and off while a game runs, also on a Mac. There the layer's property alone shows nothing: Metal loads the HUD at its first use, and only if `MTL_HUD_ENABLED` is set by then. So if the switch is on, the app sets it as it is loaded (`hudFirst`): macOS itself uses Metal for the window, which can be before any other code of the app. Turned on later, the app sets it and loads `libMTLHud.dylib` itself. It is not loaded before someone wants it: hidden, it still took a tenth more processor time in a small program with 4,000 draws a frame. The size it shows is the one the game draws. On a Mac it is smaller than Apple draws it, unless `MTL_HUD_SCALE` is set.

`ios/PerfMonitor.m` measures all of it on one thread and writes `perf:` lines to the log every five seconds: frame times on the processor's side and on the screen, what limits the rate, core speed, time spent queued for a core, each busy thread's time per frame, memory, heat, low power mode and the rests. Each hitch (a frame 1.5 times longer than usual) gets a line with its measured parts and where the presenting thread and the busiest others were during it. Slow stretches also list where those threads were, 100 times a second, as offsets into the app's executable. `offset<function>` is a system function called from that offset.

`limited by` means the following. `30 fps cap`, `40 fps cap`, `60 fps cap` and `120 fps cap`: the rate holds steady there. `the screen`: an iPhone or iPad draws as fast as its screen shows. `graphics`: the GPU is busy nearly all the time. `processor`: one thread fills a core. A thread that waits in a loop looks the same, and the samples tell them apart. `waiting`: neither, so threads wait for each other, files or the screen.

A stutter can come from this runtime itself. So every function of Windows that a program calls is timed, in 32-bit and 64-bit games (`runtime/slow.h`), and one that took 5 ms or more is in the log. Below a hitch:

```
perf:   call: VirtualAlloc took 90 ms on game FAsyncLoadingThread
perf:   lock: game main waited 88 ms for a critical section held by game FAsyncLoadingThread, in VirtualAlloc; there: 1a2b3c*8
```

- `call` has the function, how long it took and on which thread. Time in the program's own code, such as a window procedure, does not count. Functions that are meant to wait, such as `Sleep`, `WaitForSingleObject` and `Present`, are left out. A function that does next to nothing is there when its thread was kept off its core.
- `lock` has who waited, who had the lock, what function that thread was in and where. This covers critical sections and slim locks. If the holder waited for another lock itself, the line says who had that one. Without `held by`, the wait was over before the monitor looked, which it does 100 times a second.
- Every five seconds `perf: slow calls:` and `perf: slow locks:` add up all of them, also those that cost no frame.
- A thread has the name that a 64-bit program gave it (`SetThreadDescription`), with `game` in front.

In the hitch line itself, 64-bit games fill in the following. `draws`, `passes`, `uploads`, `textures` and `pipelines` at the end count the work of all threads for that frame. The times before them are those of the thread that shows the frames: `uploads` making buffers and textures, `screen` waiting for a drawable, `draws` handing over command lists, `files` in file calls, `idle` waiting for other threads and locks, `clock` sleeping, and `ran` on a core. Only `pipelines` is of all threads. Direct3D 11 has no times for `uploads`, `draws` and `pipelines`.

The report tool turns a shared log into a timeline, the causes of slow stretches and hitches in order of lost time, and the functions the threads were in. Give it the symbols that `--ipa` wrote for the same build:

```sh
tools/perf_report.py Current.log --symbols MyGame-Unsigned.ipa.symbols
```

A new renderer joins by taking its drawables from `daisy_next_drawable`, showing them with `daisy_show` and calling `daisy_gpu_ran` and `daisy_frame_shown` (`ios/PerfMonitor.h`). `tests/ios/test_perf.py` runs the monitor and the report on a program whose slow frames have known causes, and `tests/ios/test_slow_log.py` on one with slow calls and locks.

### Launch options

The gear on the launch screen has the program's launch options in one line. In the app for many games they are on the game's page, and for a game on a Mac on its page in the Transplant app. It starts with those of the build (`--args`). A change is kept on the device and used the next time you press Play, in PE32 and PE32+ apps. Spaces separate options, and quotes keep one with spaces together. **Reset** goes back to the build's own. A game that starts through a launcher gets them after the launcher's. An Unreal Engine game gets those of its starter first, the small program at the top of its folder that a build does not run: `tools/unreal_starter.py` reads them from it, and the project or package has them as `DaisyStarterOptions`, so they stay when you change your own line or Reset it. Satisfactory needs `FactoryGame` that way to find its files. The log says which were used: `DAISY launch options, changed in the app: -novid`. An app that was updated keeps the changed line until Reset. During play the settings sheet does not show it, because a program reads its options once.

The Steam choice, the translated files and the shaders are part of the build and need a new one. The code is in `ios/LaunchOptions.h` and `ios/TouchController.m`.

### Asset mods

New projects include **Settings → Manage Mods** for PE32 and PE32+. If the Files picker is unavailable, [put a mod ZIP in the game’s Documents/Mods folder](IOS-MODS.md#import-without-a-files-picker) and tap its name in Manage Mods. See [package layouts, launch recovery and compatibility](IOS-MODS.md). Regenerate older projects once to include the runtime and settings. The game ZIP stays separate.

### Touch controller

The UIKit pad defaults to XInput. Select the input method at build time with `--touch-input`.

| Mode | Games | What the game receives |
|---|---|---|
| `xinput` (default) | PE32 and PE32+ | Player one through XInput |
| `dinput` | PE32 DirectInput 8 | One gamepad with X, Y, Z and Rz axes, 12 buttons and a POV hat. Touch and the first paired extended controller share it. Triggers act as buttons. Force feedback is unsupported. |
| `keyboard` | PE32 games with keyboard and mouse controls | Left stick sends WASD, right stick sends keypad directions and D-pad sends arrows. Menu sends Enter, View sends Tab, A sends Space and B sends Escape. X and Y click left and right. LB and RB send Shift and Space. LT and RT send S and W. |

For a PE32 game that pauses on Escape, add `--touch-menu-escape` to send a timed Escape press from the virtual Menu button. Physical controller mappings stay unchanged.

Some PE32 games draw their own menu pointer and move it by the mouse's movement alone. A finger then works like a trackpad: drag to move the pointer, tap to click where it is. Add `--tap-pointer N` to make a tap move it to the finger first. N is how much mouse movement takes the pointer one pixel further, at the game's own mouse sensitivity. If the player changes that sensitivity, taps miss. The app pushes the pointer into the top left corner and then to the finger, so the game's pointer has to stop at the screen's edges. In play the same tap would turn the view, so it only clicks for two seconds after a stick was used.

DirectInput mode supports both immediate and buffered reads. Check **Input Log** for a rising read count, then confirm the game actually responds. The game controls its own tutorial text. Keyboard mode shows the pad on the first frame and sends key transitions even if the game never queries a controller.

An older generated project gets the files it lacks from `tools/rebuild_ios.py`. In gamepad modes the overlay appears when the game first reads player one.
Games that switch prompts based on
the last input may need a first D-pad or stick movement.

- A stick starts wherever a thumb lands on its side of the screen, below the shoulder
  buttons, and follows a thumb that drifts away. It returns to its place on release.
  The middle and the top of the screen stay with the game. Turn off **Floating Sticks**
  to use only the drawn sticks. In keyboard mode the right stick never floats, because
  a drag there turns the view.
- Double-tap a stick for L3 or R3 and hold the second tap to keep it pressed. LT and RT
  apply full trigger pressure.
- A near miss counts for the nearest button, and the middle between A, B, X and Y belongs
  to them, not to the stick. A thumb can roll from one to another without leaving the screen.
- The two overlapping rectangles and the three lines are View and Menu.
- Tap the gear for the settings sheet. **Show** has four choices. *Always* keeps the
  controls up. *Auto*, the default, fades them ten seconds after the last release, or
  when a controller connects. A floating stick still answers while they are faded, and so do
  the D-pad and A, B, X and Y where it would float, unless the game shows its pointer. The
  other buttons need a first touch, which goes to the game. *Minimal* keeps
  the D-pad and A, B, X and Y, and draws the rest while it is pressed; every control
  works. *Off* gives the entire canvas to pointer input.
  The gear always remains accessible.
- **Opacity** goes down to 5%. The gear and keyboard buttons follow it down to 20%.
  A pressed button stays at least half visible. A stick that
  floats onto the D-pad or A, B, X and Y is drawn under them, and they still take taps.
- **Edit Layout** covers the game and lets each control be dragged, resized or hidden.
  A, B, X and Y move together. A control snaps back near its own place, and Reset
  restores them all, with the trackpad and keys that the profile began with. **Add Trackpad
  or Keys** has a trackpad, mouse buttons and every key of a keyboard. Wide and narrow screens have separate layouts, kept as parts of the
  safe area. The game is not paused, so open its own pause menu first.
- A tap on the game moves the mouse there, waits until the game has had a frame to
  see it, then clicks. A drag holds the left button. A two-finger tap is a right
  click and a two-finger drag scrolls. A short, still tap where a stick is or floats
  goes to the game too, because menu items are often there. Buttons and the D-pad keep theirs.
  Two fingers that land together are the game's too, on either stick's side or one on
  each: a tap is a right click, and in 64-bit games a drag on one side scrolls. A mouse
  or trackpad always goes to the game there.
- While a game holds the pointer (hidden, and clipped to a point or put back to one
  place every frame), a drag turns the view and a tap clicks without moving the
  pointer. `w64/pointer_state.h` decides this for both runtimes.
- A game that hides the cursor and registers for raw mouse input also captures a
  physical mouse on Mac Catalyst and, when iPadOS allows it, on iPad. This leaves
  touch gestures unchanged. Showing the cursor or unregistering the mouse ends
  this form of capture. Opening settings or the keyboard temporarily releases it.
- The keyboard button next to the gear opens the iOS keyboard. Characters reach the
  game as US-layout keys and as text; accented letters and emoji are text only. The
  bar above it has Esc, Tab, Paste, Ctrl, Shift, Alt, arrows and F1 to F12. Paste, and
  Command+V on a hardware keyboard, type what was copied, so they work in games that know
  no clipboard. Command+A, C, X and Z reach the game as Ctrl+A, C, X and Z. Ctrl+V is
  left to the game. Ctrl, Shift and
  Alt hold for one key, or stay down after a double-tap. A tapped `Edit` or
  `RichEdit` field in a 64-bit program opens the keyboard by itself. Fields a game
  draws itself, such as Unity's, need the button. The picture may slide up but
  keeps its size and resolution.
- **Haptics** taps when a button, L3 or R3 goes down.
- In gamepad modes, **Input Log** shows the player-one read count, packet number, recent
  buttons and stick axes. Changes read by the game also go to stderr in the
  session log when diagnostics are enabled. Input logging is off by default.
- In gamepad modes, player one remains connected when the overlay fades. On an iPhone or iPad it also does when the overlay
  is hidden. On a Mac player one is there only while the overlay is on or a controller is connected, because a game that
  finds a gamepad may hide its pointer. When that changes during a game, its windows get `WM_DEVICECHANGE`, as on Windows, so a
  game that looks for controllers only then finds it. A physical controller shares that slot. Its buttons work alongside touch, and a moved
  virtual stick takes over its corresponding axis pair until centered.

Run `python3 -m unittest discover -s tests/ios` to check sampling and packet
behavior. This also runs the UIKit checks on the Mac (`tests/ios/touch_ui.sh mac`).
With an arm64 simulator booted, run `tests/ios/touch_ui.sh <UDID>`
to exercise UIKit hit testing, control tracking and simultaneous inputs. The
standalone probe dispatches the registered actions itself because it runs
without UIApplication. Also test a real game to verify system event delivery.

#### Control profiles

A profile holds the layout for wide and narrow screens, **Show**, **Gamepad** (whether its
pieces are there at all), **Floating Sticks**, **Opacity**, **Haptics**, and the trackpad
and keys. Frame rate, resolution and diagnostics are not in it.

- **Global** is what a game uses until it has something else. The first time, it is the
  standard gamepad.
- Profiles of the player have a name. Several games can share one, or a game has its own.
- **Gamepad**, **Trackpad**, **Trackpad and WASD** and **Gamepad and Keys** come with Transplant and
  cannot be changed. A change made while playing with one goes into a new profile for that game.
- Some games have a recommended one. It counts until the player chooses, also if that
  choice is Global, and **Recommended for this game** goes back to it.

In the library, **Settings > Controls** lists them with the games that use each, and makes,
renames, duplicates and deletes them. **Controls** on a game's page chooses one. In a game,
the first row under **Controls** in the settings sheet does the same at once. When the profile
is shared, the row says which games a change also reaches, and **Edit Layout** asks first
whether it is only for this game. The app of a single game has the same sheet, with *Default*
in place of Global.

`ios/ControlProfiles.m` keeps them in the preferences as `DaisyControlProfiles` and leaves out
what is damaged. `ios/ControlsUI.m` has the pages, and `ios/TouchDeck.m` the trackpad and keys.

**Quick Switch.** The button with two arrows beside the settings button changes to another profile and
back, for a game that needs a gamepad in one place and keys in another. Its name shows for a moment,
and everything that was held goes up first. Hold the button for all profiles and **Edit Layout**.

- To begin with, a gamepad changes to Trackpad and WASD, and keys change to the gamepad. After that it
  is the profile that was in use before, for each game by itself.
- **Quick Switch** in the settings sheet chooses the other one, or takes the button away. On a Mac there
  is no button until it is chosen there.
- The button is in the same place in both profiles, so tapping it twice goes there and back.

A game is recognised by its EXE, because whoever builds it chooses the bundle ID. The table at
the end of `ios/ControlProfiles.m` has the known ones:

| Game | Starts with |
|---|---|
| Left 4 Dead, Left 4 Dead 2 | Trackpad and WASD, unless the launch options have `360controller`. Then Global |
| Dead Island | Trackpad and WASD. For a gamepad, also choose *Xbox controller* in the game's options |

Builds write the EXE's name to Info.plist as `DaisyProgram`. To recommend one for another game, build it with `--controls mouse` or
`--controls wasd`, which goes before the table.

`tests/ios/test_control_profiles.py` checks the store, with damaged data too, and the table.

#### Trackpad and keys

A profile can have a trackpad, mouse buttons and single keys on the screen (`ios/TouchDeck.m`), for
games that want a mouse and keyboard, or a few keys beside a gamepad. Three sets are ready: Trackpad,
Trackpad and WASD, and Gamepad and Keys, which has Esc, Tab, T and G around a whole gamepad.

- The trackpad moves the pointer from where it is, as on a laptop. A tap clicks, a tap with two
  fingers is a right click, and two fingers that drag turn the wheel. Tap and drag, or hold still
  and drag, to drag with the left button. Hold to drag is off while the game holds the pointer,
  because a resting thumb would fire there. The left and right buttons along its lower edge can be
  held while the same finger or another moves.
- Keys can be held together, and a thumb can slide from one to the next. A key set to *Toggle*
  stays down until it is tapped again. A quick tap stays down for two frames, so that a game that
  looks once a frame sees it.
- In the layout editor, **Add Buttons or Keys** has a page each for the keyboard, the mouse and the
  gamepad. Tap one to add it, and again to take it off. It goes to the nearest free place. Drag to
  move, pull the corner to resize. WASD and the arrow keys move as one; the options separate them.
- Any profile can have both. A gamepad piece that is added to a set of keys comes alone. What was
  arranged with the screen held one way finds a free place the other way, and a key that a button would
  cover on another screen moves beside it. A finger between a button and a key gets the nearer one,
  and a button that lies on the trackpad comes before it.
- iOS draws no pointer for a finger, so the deck draws an arrow. Turn **Show Pointer** off for a
  game that draws its own.
- A key that a real keyboard and the deck hold at the same time goes up when both let go.
- A key that is held, real or of the deck, comes again after 0.45 s and then about 30 times a second, as on Windows and macOS
  (`runtime/key_repeat.h`). Only the last key pressed does, and Shift, Ctrl and Alt never do. DirectInput tells of it once.

Input goes through `daisy_deck_key`, `daisy_deck_move`, `daisy_deck_wheel` and `daisy_deck_pointer` in
`ios/user32_uikit.m` and `w64/user32.m`, and reaches window messages, GetAsyncKeyState and raw input.
`tests/ios/deck_ui.sh mac` or `deck_ui.sh <UDID>` checks the controls. `tests/ios/deck_game.sh` makes a
32-bit and a 64-bit game that log all input.

### Opening and saving files

When a game asks its system for a file, it gets the file picker of iOS: `NSOpenPanel` and `NSSavePanel` of a Mac game, `GetOpenFileName`, `GetSaveFileName` and the newer file dialogs of a 64-bit Windows game, and `GetOpenFileName` and `GetSaveFileName` of a 32-bit one (`runtime/file_panel.h`). A game that draws its own list of files does not ask, and sees only its own files.

- **Open** gives the game the file itself and not a copy, so saving over it works. Only the kinds that the game names can be chosen, and everything when it names "all files".
- **Save** puts an empty file where the person chooses, and the game writes into it. iOS lets the app into that file and not into its folder. A game that writes a second file beside it, or refuses a file that already exists, cannot save there.
- **Paths**: a 32-bit game gets a path on drive `Z:`, which is the device's own root, and a 64-bit one a path on `C:`. A file stays open to the app until it is closed, so a list of recent files may not work the next time.
- **In LiveContainer** the picker gives nothing back. A list shows the files in the app's own Documents folder instead, and a save goes there under a name that is free.
- **From a block on the main queue** a Mac game that waits for the answer is told at once that it was cancelled, and the log says so. The picker needs that queue and would never answer. `beginWithCompletionHandler:` works from there.

`tests/ios/files_game.sh` builds a small game of each kind to try it.

### Leaving the app and coming back

`ios/Background.m` handles this for every program. When the app leaves the
screen, the program waits at its next frame and all its sound is paused, so iOS
can suspend it and other apps can play. Both go on when it is back. Sound that a
call or another app interrupted starts again when the interruption ends, or when
the app is next in front. The log has a `sound:` line for each of these.

On a Mac, and while the library shows, the program's threads run on. There one
frame goes through every ten seconds, without sound. An Unreal Engine game that
gets none for 120 seconds takes itself for hung and closes.

A new sound output has to include `runtime/Background.h`, which stands in for the
Audio Queue calls. A new renderer has to call `daisy_wait_front` before it
presents. `tests/ios/test_background.py` checks both kinds of return.

### Collecting iOS diagnostics

New generated projects use `ios/Diagnostics.m` and
`DAISY_IOS_DIAGNOSTICS=1`. Diagnostics redirect stderr to
`Documents/DAISY Logs/Current.log` before the game starts. The next launch
moves it to `Previous.log` and retains one more generation as `Older.log`.
The runtime also rolls over files larger than 4 MiB at its next periodic
check. Capture the logs promptly after a failure. Files stay local unless
you choose to share them. Review logs for file paths or game details before
sending.

Open the controller gear and tap **Share Logs…**, or open the app's directory
in Files and select **DAISY Logs**. File sharing makes the app's Documents
directory visible. The runtime keeps its seeded game data in Application
Support. A tap on the share icon opens the system share sheet with snapshots
of the available logs.

Logs include the OS and app build, main image address, process memory,
thermal state, lifecycle events, the renderer's frame statistics, guest
signal reports and uncaught Objective-C exception details when available.
Input tracing is independently switchable. A system kill or a failure before
the process reaches main can leave no final error line. Keep the matching
executable and dSYM on the build machine for symbolication.
