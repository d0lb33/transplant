# Working on Transplant

## Goal

Transplant is a fork of DAISY that brings Windows games to iOS, iPadOS and macOS, and Mac games to iOS and iPadOS. Call the project Transplant in prose. DAISY is the upstream project and its translator. Keep `DAISY_*` variables, file names and log prefixes as they are, so changes can move between the two.

Make it practical to take a legally owned Windows game from a working Mac baseline to a playable, diagnosable native ARM64 iPhone or iPad app. DAISY translates PE32 and PE32+ guest code ahead of time. Keep the device path independent of Wine, a VM, CPU JIT and a tethered debugger.

Everything in a game has to work on its first build. Do not settle for a fix that needs a person to play first and build again: prepare it from the game's files, or have the app work it out while the game runs. A later build may only make it faster.

A successful port should be reproducible from a clean checkout, a private game directory and a short options file. L.A. Noire was the first end-to-end test for this integration. Recommended settings and test results of games that have run on a device are public, in [games](games/README.md). Account configuration, local paths and everything else about a port belong in the private port record. Prefer fixes based on Windows API behavior, shader state or host capabilities. Verify them with small independent fixtures.

## Start here

- Read [the porting guide](docs/WINDOWS-GAME-PORTING.md) for intake, sandboxed Mac testing, conversion, signing and troubleshooting. Copy [the port record](docs/PORT-RECORD.md) into `private/games/<title>` for each title.
- Read [the platform notes](docs/IOS.md) for architecture, supported APIs, ownership verification, touch controls and logs.
- Check `git status -sb` and `git remote -v`. The destination for this integration is `d0lb33/transplant`, branch `main`. In the original workspace `fork` points there, `origin` points to nullmoth and `ipad` points to orisson003. Verify the destination before publishing. Keep upstream contributions separate and only submit them when requested.
- Look in `private/README.md` first if that folder exists. It lists the games on this machine with their files, zips, IPAs, logs and projects. See Private files below.
- Keep this file authoritative. `CLAUDE.md` is a relative symlink to `AGENTS.md`.

## Where to change behavior

| Area | Starting points |
|---|---|
| Recommended settings per game, and what was tested | `games/`, `tests/ios/test_games.py` |
| Reusing ARM64 translations and compiled guest code, cache limits and build counts | `tools/lift_cache.py`, `tools/buildcache.py`, `tools/build_ios.py`, `tools/build.py`, `tools/daisy64.py`, `tools/port_setup.py`, `tests/ios/test_incremental.py`, `tests/ios/test_cache_processes.py` |
| What the Mac and iPhone or iPad builds of a game share, and where a 64-bit game's modules are | `docs/WINDOWS-GAME-PORTING.md` (Switching between the Mac and an iPhone or iPad), `tools/buildcache.py` (`_same_input`, `name_earlier`), `tools/build_ios.py` (`layout64`, `share_earlier`), `tools/port_setup.py` (`library_place`), `tests/ios/test_shared_builds.py`, `tests/ios/switch.sh`, `tests/ios/switch32.sh` |
| Where a game's modules are, kept for all its file sets and both systems | `docs/WINDOWS-GAME-PORTING.md` (Switching between the Mac and an iPhone or iPad), `tools/module_places.py`, `tools/build_ios.py` (`settled64`, `guest_modules`), `tests/ios/test_module_places.py` |
| Compiling only the functions that changed, and where a module's code is cut into files | `docs/WINDOWS-GAME-PORTING.md`, `tools/guest_parts.py`, `pe2mac/lift_a64.py` (`OWN`, `shards`), `tests/ios/test_guest_parts.py` |
| What a build will find in the cache, what each game has in it, and deleting only what the person chooses | `docs/WINDOWS-GAME-PORTING.md` (Incremental builds), `tools/pieces.py`, `tools/buildcache.py` (`_listing`, `delete`, `_told`), `tools/port_setup.py` (`listed`, `forecasts`), `app/transplant/Cache.swift`, `tests/ios/test_pieces.py` |
| The build queue of the Mac app: one build after another, also overnight | `docs/WINDOWS-GAME-PORTING.md` (Use the Transplant app instead), `app/transplant/Queue.swift`, `app/transplant/Port.swift` (`build`), `tests/ios/queue.sh` |
| What everything takes on the Mac, and where it is: the Storage page and its ring | `tools/storage.py`, `app/transplant/Storage.swift`, `tests/ios/test_storage.py` |
| How translated code is linked, so that its returns stay near | `docs/IOS.md` (Returns stay near), `tools/buildcache.py` (`LINK_GUEST`), `runtime/arm64/pinned.h` (`A64_RETURN`), `tests/ios/test_near_returns.py` |
| What a call, an error of the program and a misaligned locked instruction take in translated code, and the compiler's options for it | `docs/IOS.md` (Nothing twice around a call), `runtime/arm64/pinned.h` (`A64_BL`, `A64_STOP`), `runtime/arm64/x86cpu.h` (`a64_ulock`), `tools/buildcache.py` (`GUEST_CC`), `tests/ios/test_short_code.py`, `tests/arm64/fault64.c` |
| The older math of 32-bit games (x87): its registers in locals of a function, and random x87 programs that check it | `docs/IOS.md` (Older math of 32-bit games), `docs/ARM64.md`, `pe2mac/lift_a64.py` (`x87_plan`, `x87_out`, `X87_MOVES`), `tests/arm64/random_x87.py`, `tests/ios/test_random_x87.py` |
| Which programs are told that the processor has AVX | `docs/IOS.md` (AVX is not offered), `runtime/arm64/x86cpu.h` (`a64_avx_of`), `pe2mac/lift_a64.py` (`made_for_avx`), `tests/ios/test_avx_offer.py` |
| How fast translated code is beside native code, and random programs that check what works across many instructions | `docs/ARM64.md` (Checking it), `tests/arm64/patterns.c`, `tests/arm64/patterns.py`, `tests/arm64/random_code.py`, `tests/ios/test_random_code.py` |
| Compiling a file a slice at a time, so that more fit in the memory | `docs/WINDOWS-GAME-PORTING.md`, `tools/guest_slices.py`, `tests/ios/test_guest_slices.py` |
| Processor instructions that do nothing here, such as reading a shadow stack that is not there (`rdsspq`) | `pe2mac/lift_a64.py` (`i_nop`), `tests/ios/test_shadow_stack.py` |
| How many files a build translates or compiles at once | `tools/build_jobs.py`, `tools/build.py` (`all_a64`), `docs/WINDOWS-GAME-PORTING.md`, `tests/ios/test_build_jobs.py` |
| The bar and time left of each step of a build | `tools/port_setup.py` (`bar`, `Pace`, `Progress`), `tools/build_ios.py` (`tell_step`, `tell_modules`), `app/transplant/Port.swift` (`Step`), `tests/ios/test_port_setup.py` |
| Compressed Windows modules and cached working copies | `tools/prepare_pe.py`, `pe2mac/wus.py`, `tools/port_setup.py`, `tests/ios/test_prepare_pe.py`, `tests/ios/test_wus.py` |
| Intake, dependency discovery and Mac baseline | `tools/intake.py`, `tools/build.py`, `tools/daisy64.py` |
| Guest translation, imports and memory layout | `pe2mac/`, `tools/sign_masks.py`, `runtime/arm64/glue.c`, `runtime/k32_core.c`, `w64/` |
| Where everything is: the Transplant folder, its cache and its limit | `tools/places.py`, `app/transplant/Places.swift`, `tests/ios/test_places.py` |
| Tests that never touch a person's folders | `tests/ios/sandbox.py`, `tests/ios/sandbox.sh` |
| A dropped game: its copy in the Transplant folder | `tools/bring.py`, `tests/ios/test_places.py` |
| First run, guide and settings of the Mac app | `app/transplant/Welcome.swift`, `Guide.swift`, `Preferences.swift`, `Sunrise.swift` |
| First run on an iPhone or iPad | `ios/LibraryUI.m` (`DaisyGuide`), `docs/IOS.md` (Many games in one app) |
| What the Mac app holds, its icon, signing and the installer | `docs/RELEASE.md`, `app/transplant/bundle.py`, `converter/`, `icon.py`, `sign.sh`, `make_dmg.sh`, `installer/` |
| The release that every push to `main` publishes, releasing from this Mac (`release.py now`), and how the Mac app updates itself | `docs/RELEASE.md`, `.github/workflows/release.yml`, `app/transplant/release.py`, `release_key.sh`, `Update.swift`, `Updates.swift`, `tests/ios/test_updates.py` |
| The sample game | `games/sample/` |
| Opening the Mac app as the checkout has it, built only when something changed (**Transplant Dev** in Applications) | `docs/RELEASE.md` (While you work on it), `app/transplant/latest.py`, `app/transplant/Latest.swift`, `tests/ios/test_latest.py` |
| The name and icon of a game's app on a Mac | `tools/build_ios.py` (`mac_looks`, `shown_name`), `tools/exeicon.py` (`icon_set`), `tests/ios/test_build_ios.py` |
| The Mac app that sets up and builds a game | `app/transplant/` (`LibraryView.swift`, `GamePage.swift`, `PhoneApp.swift`, `Cover.swift`), `tools/port_setup.py`, `tests/ios/test_port_setup.py` |
| What a Mac needs before the app can build, and its checklist | `app/transplant/ThisMac.swift`, `app/transplant/Setup.swift`, `tests/ios/test_this_mac.py` |
| Intel Mac games: translating them for iOS | `docs/MAC-GAMES.md` (Intel games), `docs/MAC64.md`, `tools/build_m64.py`, `tools/mac_port.py` (`intel`), `tools/cxx_kit.py`, `runtime/m64/` (`M64_GAME`), `macios/kit/System.m` (`take`), `tests/mac64/`, `tests/ios/mac_game.sh` (`ARCH=x86_64`) |
| Mac games: finding, converting and packaging them, their profiles, and the Mac library they run on | `docs/MAC-GAMES.md`, `tools/mac_port.py`, `tools/mac_image.py`, `macios/kit/`, `games/mac/`, `ios/Library.m` (`macPackage`), `tests/ios/test_mac_games.py`, `tests/ios/mac_game.sh` |
| What a Mac game writes into its own folder | `ios/MacFiles.m`, `ios/Library.m` (`tidy`), `tests/ios/test_mac_files.py`, `docs/MAC-GAMES.md` (Play) |
| Steam choices, added files, file sets and DLL providers | `app/transplant/FileSets.swift`, `tools/variants64.py`, `tools/port_setup.py` (`variant`), `w64/providers.h`, `w64/loader.c`, `tests/ios/test_variants64.py`, `tests/ios/variants64.sh` |
| Libraries of a 64-bit game, Unity plug-ins of Mono and IL2CPP games, and the games of a collection to include | `tools/libraries64.py`, `tools/port_setup.py` (`libraries_of`, `with_libraries`), `app/transplant/Libraries.swift`, `tests/ios/test_libraries64.py`, `docs/IOS.md` |
| Microsoft libraries a game lacks, which a build downloads from Microsoft, and why a game closed | `tools/ms_runtime.py`, `tools/ms_download.py`, `tests/ios/test_ms_download.py`, `tools/port_setup.py` (`why`), `docs/IOS.md` |
| Xcode projects, SDK selection, build identity and export | `tools/build_ios.py`, `tools/rebuild_ios.py`, `tools/ios_shaderlib.py`, `tools/package_ios.py` |
| Backups of saves, restoring and deleting them | `ios/Saves.m`, `ios/LibraryUI.m` (`DaisySavesPage`), `tests/ios/test_saves.py`, `docs/IOS.md` (Saves) |
| The library of games in one app, its screens, and controller menus | `ios/Library.m`, `ios/LibraryUI.m`, `ios/PadMenu.m`, `ios/Glass.h`, `tools/build_library.py`, `tests/ios/library.sh` |
| Launch, writable data and crash evidence | `ios/AppHost.m`, `ios/AppHost64.m`, `ios/seed_data.m`, `ios/Diagnostics.m` |
| The frame rate, resolution and what is shown over the picture, chosen before a game starts | `docs/IOS.md` (On a Mac, Many games in one app), `ios/LibraryUI.m` (`DaisyGamePage`, `look`), `app/transplant/GameSettings.swift` (`Picture`), `app/transplant/Port.swift` (`opening`), `tests/ios/test_mac_play.py` |
| How a game starts on a Mac: at once, with the launch options and mods of its page in the Transplant app | `docs/IOS.md` (On a Mac), `ios/Launcher.m` (`daisy_launch`), `ios/LaunchOptions.h` (`daisy_from_transplant`), `app/transplant/Mods.swift`, `ios/GameSource.m` (`given`), `app/transplant/Port.swift` (`opening`, `macFiles`), `tests/ios/test_mac_play.py`, `tests/ios/mac_mods.sh`, `tests/ios/mac_files.sh` |
| Asset overrides, profiles and adapters | `docs/IOS-MODS.md`, `runtime/ModFS.h`, `ios/Mods.m`, `ios/ModPackage.m`, `ios/ModsUI.m`, `tests/ios/test_mods.py` |
| Launcher, slim apps, game zip, and playing from it | `tools/game_data.py`, `ios/Launcher.m`, `ios/game_import.m`, `ios/GameSource.m`, `ios/zip_stream.m`, `ios/zip_blocks.c`, `tools/pack_blocks.c`, `runtime/ZipFS.h`, `tests/ios/test_zip_reuse.py` |
| Moving a game's files to a folder or drive and back | `tools/game_place.py`, `tools/port_setup.py` (`move`, `settle`), `app/transplant/Place.swift`, `ios/GameMove.m`, `ios/GameSource.m`, `ios/LibraryUI.m` (`DaisyFilesPage`), `tests/ios/test_game_place.py`, `tests/ios/test_game_move.py`, `docs/IOS.md`, `docs/WINDOWS-GAME-PORTING.md` |
| Keeping only a game's compressed zip, and unzipping it for a build | `tools/game_kept.py`, `tools/port_setup.py` (`keep-zip`, `restore`), `tools/pack_blocks.c` (`from`), `app/transplant/Place.swift`, `tests/ios/test_game_kept.py`, `docs/WINDOWS-GAME-PORTING.md` |
| D3D9 shaders in a build | `tools/find_d3d9_shaders.py`, `tools/d3d9_recipes.c`, `tools/ios_shaderlib.py`, `tests/ios/test_d3d9_shaders.py` |
| Unity and D3D11 shaders for iOS | `tools/find_d3d11_shaders.py`, `tests/ios/test_d3d11_shaders.py`, `tools/unity_shaders.py`, `tools/build_dx11lib.py`, `tools/convert_learned_stages.py`, `pe2mac/dxbc.py` |
| What Unity's scripts pass to the engine, to DLLs and to Burst functions, and the size of each argument | `docs/UNITY.md` (4.3 to 4.5), `tools/unity.py` (`shape`, `stack_sizes`), `tools/unity_gen.py` (`parse_shape`, `burst_methods`), `tests/ios/test_unity_stack_arguments.py` |
| Tessellated Direct3D 11 draws, and buffers that shaders append to and consume from | `docs/IOS.md` (Direct3D 11 shaders), `w64/d3d11_tess.h`, `pe2mac/dxbc.py` and `w64/dxbc.c` (`tess`, `hull`), `tools/build_dx11lib.py`, `w64/d3d11.m` (`counter`), `tests/ios/test_tessellation64.py` |
| D3D11 shaders made on the device, and `D3DReflect` | `w64/dxbc.c` (the same as `pe2mac/dxbc.py`), `w64/d3d11.m` (`made_here`), `w64/d3dreflect.c`, `tests/ios/test_dxbc.py`, `tests/ios/shaders64.sh` |
| The same saves and launch options on every paired device, and which save is later | `docs/IOS.md` (The same saves on every device), `ios/SaveSync.h`, `ios/SaveSync.m`, `ios/SyncLink.h`, `ios/SyncLink.m`, `app/transplant/SaveSync.swift`, `app/transplant/Engine.h`, `ios/LibraryUI.m` (`chooseSaves`), `tests/ios/test_save_sync.py`, `tests/ios/test_sync_devices.py` |
| Pairing with a Mac or another device, sending games and the app to a device, keeping names and covers the same on both, and its live log | `ios/Nearby.h`, `ios/Nearby.m`, `ios/NearbyWire.h`, `ios/NearbyOut.m`, `ios/LibraryUI.m` (`DaisyFromMac`), `app/transplant/Nearby.swift`, `app/transplant/Devices.swift`, `app/transplant/SendSheet.swift`, `tests/ios/nearby.sh`, `tests/ios/transfer.sh` |
| Updating the app on an iPhone or iPad without a new IPA: the starter, the engine, going back to the engine in the app, and sending it along with a game | `docs/IOS.md` (Engine updates), `ios/Starter.m`, `ios/Engine.h`, `ios/Engine.m`, `tools/build_library.py` (`split`, `engine_package`), `tools/port_setup.py` (`phone_state`), `app/transplant/Nearby.swift` (`refresh`), `app/transplant/PhoneApp.swift`, `tests/ios/test_engine_update.py`, `tests/ios/nearby.sh`, `tests/ios/library.sh` |
| Which packages the app of many games takes after an update | `runtime/library_version.json`, `tools/build_library.py` (`abi`), `ios/Library.m` (`fits`), `tests/ios/test_package_version.py` |
| Calls from our code into a 64-bit program, which must never jump to its pages on iOS | `w64/a64entry.h`, `w64/a64.h` (`A64_FN`, `A64_ONCE`), `tests/ios/test_entry_points64.py` |
| One app that holds many games, packages, signing on the device | `docs/IOS.md` (Many games in one app), `tools/build_library.py`, `runtime/game_library.h`, `runtime/arm64/game_library.c`, `runtime/arm64/game_library64.c`, `ios/Engine64.h`, `ios/Library.m`, `ios/GameSign.m`, `tests/ios/library.sh`, `tests/ios/certificate.sh` |
| A launcher that starts the game | `runtime/process.inc`, `runtime/guest_launch.h`, `ios/GuestHost.h`, `ios/GuestLauncher.m`, `tests/ios/launcher.sh` |
| Launch options that an Unreal Engine game's starter gives it | `tools/unreal_starter.py`, `tools/build_ios.py` (`starter`), `ios/LaunchOptions.h` (`daisy_with_starter`), `tests/ios/test_unreal_starter.py` |
| Direct3D 11 pipelines kept for the next launch, and draws left out until theirs is ready | `w64/d3d11_pipes.h`, `w64/d3d11.m` (`may_skip`, `wait_a_little`), `tests/ios/test_pipes64.py`, `tests/ios/test_later64.py` |
| Direct3D 12 shaders that an iPhone or iPad makes itself (off by default), and when the app of many games has what that takes | `docs/IOS.md` (Direct3D 12 shaders made on the device), `w64/dxil_metal.cpp`, `w64/d3d12_made.h`, `tools/dxil_kit.py`, `tools/build_ios.py` (`shader_maker`), `tools/port_setup.py` (`translator_wanted`), `tests/ios/test_made12.py`, `tests/ios/shaders12.sh` |
| Geometry shaders, and tessellation in Direct3D 12, that work on the first build: which shaders they go with, for any vertex layout and root signature | `docs/IOS.md` (Geometry shaders), `tools/geometry.py`, `tools/stagemerge.py` (`anyload`), `tools/gsmerge.py`, `tools/tessellate.hlsl` and `tools/stagemerge.py` (`patches`) for tessellation as an amplification and a mesh shader, `w64/d3d12.h` (`merged12`, `inputs12`, `vxroot`, `d11x`, `mesh11`), `w64/d3d12_own.h` (`own_pair`), `tests/ios/test_geometry.py`, `tests/ios/test_meshed.py` |
| Every Direct3D 12 shader in a game's files, ready for any root signature, and reading Unreal Engine's archives | `docs/IOS.md` (Direct3D 12 shaders), `tools/dx12_library.py`, `tools/dx12_own.py`, `tools/unreal_archives.py`, `tools/oodle/`, `tools/port_setup.py` (`library_12`), `w64/d3d12_own.h`, `tests/ios/test_own12.py` |
| Settings of Apple's shader converter, and making shaders again after they change | `docs/IOS.md` (Direct3D 12 shaders made on the device), `tools/msc12/target_os.c`, `tools/convert_learned_stages.py` (`converter`, `drop_old`), `tests/ios/test_typed_views12.py` |
| Direct3D 12 shaders in the older form (DXBC), as Unity gives them: when a build prepares them, and what makes DXIL of them | `docs/IOS.md` (Direct3D 12 shaders), `tools/port_setup.py` (`older_for_12`), `tools/unity_shaders.py` (`graphics`), `tools/dx12_own.py` (`older`, `modern`), `tools/gsmerge.py` (`own_space`), `w64/d3d12_convert.h` (`older12`), `tests/ios/test_geometry.py`, `tests/ios/test_live_shaders12.py` |
| Direct3D 12 shaders that a Mac app converts while the game runs | `docs/IOS.md` (Direct3D 12 shaders), `w64/d3d12_convert.h`, `tools/build_ios.py` (`shader_converter`), `tests/ios/test_live_shaders12.py` |
| The processor's time stamp counter in 64-bit programs, and threads that the C runtime starts | `runtime/tsc.h`, `w64/crt.c`, `tests/ios/test_crt_threads64.py` |
| Stacks of a 64-bit program's threads, and the log of what uses the addresses | `w64/a64glue.c` (`a64_cpu`, `a64_thread_done`, `w64_find_gaps`), `w64/vm_free.h` (`w64_refused`), `ios/PerfMonitor.m` (`memoryKinds`), `tests/ios/test_thread_stacks64.py` |
| Direct3D 12 pipelines made on other threads, draws left out until theirs is ready (also in the first frames of a new view), and vertex strides kept for the next launch | `docs/IOS.md` (Direct3D 12 pipelines), `w64/d3d12_pipes.h` (`why12`, `screen12`), `w64/d3d12.h` (`gfx12`, `draw12`), `tests/ios/test_later12.py` |
| Direct3D 12 compute shaders made ahead, so that a dispatch does not wait | `w64/d3d12_own.h` (`own_kernels`), `tests/ios/test_own12.py` |
| Direct3D 11 compute shaders that do not stop the game while Metal makes them, and the memory their threads share | `docs/IOS.md` (Direct3D 11 shaders), `w64/d3d11_kernels.h`, `w64/d3d11.m` (`binds`), `tests/ios/test_kernels64.py` |
| Copies between Direct3D 12 textures of two formats | `w64/d3d12.h` (`apart12`, `thru12`), `tests/ios/test_formats12.py` |
| Which Direct3D 12 passes may overlap on the GPU and what each waits for, and which textures Metal may compress | `docs/IOS.md` (Direct3D 12 passes that overlap), `w64/d3d12_order.h`, `w64/d3d12.h` (`tdesc`), `tests/ios/test_order12.py`, `tests/ios/test_d3d12_device.py` |
| When Direct3D 12 work is handed to Metal, and the lists of the copy queue that share a command buffer | `docs/IOS.md` (Direct3D 12 work is handed over in batches), `w64/d3d12_queue.h`, `tests/ios/test_order12.py` |
| Direct3D 12 buffers that only the GPU writes, cut from large ones, and memory for root arguments that is used again | `w64/d3d12_lots.h`, `w64/d3d12_spare.h`, `tests/ios/test_lots12.py` |
| Direct3D 12 clears of a part of a target, and pixel shaders that write depth without a depth target | `w64/d3d12_clear.h`, `tests/ios/test_later12.py` |
| Functions of ours that are called without changing the processor's rounding mode | `w64/a64glue.c` (`maths`), `tests/ios/test_dispatch64.py` |
| What tells a person that a build has no Direct3D 12 shaders | `w64/d3d12_own.h` (`none_ready12`), `ios/TouchController.m` (`daisy_needs_build`), `tools/port_setup.py` (`reason`), `tests/ios/test_port_setup.py` |
| Depth that a shader reads while it is attached | `w64/d3d11.m` (`depth_state`), `tests/ios/test_read_only_depth64.py` |
| The stencil of a depth buffer as a shader reads it: in green, as in Direct3D | `w64/d3d11.m` (`tview`), `w64/d3d12.h` (`stencil_sw`), `tests/ios/test_stencil_views64.py` |
| Sound of a 64-bit game through WASAPI: even steps of 10 ms, what is ready for the device, and its threads before all others | `w64/game.m` (`pace`, `wcb`, `ar_rel`), `runtime/threads.h` (`thread_sound`), `tests/ios/test_sound_steps64.py` |
| Named pipes of 64-bit games, and how a socket is named in a folder with a long path | `w64/pipe_place.h`, `w64/k32.c` (`mkpipe`), `tests/ios/test_pipe_place64.py` |
| Sockets of 64-bit games, and which Mac apps may accept connections | `w64/net.c`, `tools/build_ios.py` (`names_dll`, `listens`), `docs/IOS.md` (On a Mac), `tests/ios/test_local_sockets64.py` |
| Windows functions that large 64-bit engines ask for, file calls that end in a routine, and PCM conversion | `w64/engines.c`, `w64/gap.c`, `w64/k32.c` (`file_ex`, `ReOpenFile`), `w64/acm.c`, `tests/ios/test_engines64.py`, `tests/ios/test_file_calls64.py` |
| Encrypted connections through Windows (Schannel), certificates in crypt32, and which Windows version a 64-bit program is told | `docs/IOS.md` (Large game engines), `w64/schannel.c`, `w64/cert.c`, `w64/k32.c` (`ver_ok`), `tests/ios/test_schannel64.py`, `tests/ios/test_version64.py` |
| WinHTTP, and keys in BCrypt | `w64/winhttp.m`, `w64/keys.c`, `w64/pro.c`, `tests/ios/test_winhttp64.py`, `tests/ios/test_keys64.py` |
| Sign-ins that a game saves (Windows' Credential Manager) | `docs/IOS.md` (Large game engines), `w64/cred.m`, `tests/ios/test_cred64.py` |
| A game's Steam add-ons: which are owned and installed | `docs/IOS.md`, `tools/steam_ios_helper.py`, `ios/SteamProfile.m`, `w64/steam_account.c`, `ios/steam_ios.m`, `tests/ios/test_steam_dlc.py` |
| A web page that a game shows through `libcef.dll` | `docs/IOS.md` (Large game engines), `w64/cef.m`, `tests/ios/test_browser64.py` |
| Which pipeline a Direct3D 11 draw gets, and what it is remembered by | `w64/d3d11.m` (`pso`, `ID`), `w64/d3d12.h` (`d11pso`), `tests/ios/test_stale_layout64.py` |
| Constants that a shader reads past the end of its buffer | `w64/d3d11.m` (`reach`, `renewed`), `tests/ios/test_short_constants64.py` |
| What a shader reads and writes past the end of a buffer | `pe2mac/dxbc.py` and `w64/dxbc.c` (`inside`), `w64/d3d11.m` (`bindstage`, `lens`), `tests/ios/test_buffer_bounds64.py` |
| Large blocks of a 64-bit game, and what it commits in its reservations, that do not count against the memory limit of iOS | `w64/disk_memory.c`, `w64/disk_memory.h`, `w64/k32.c` (`VirtualAlloc`, `va_file`, `HeapAlloc`), `w64/natives.c`, `w64/a64glue.c` (`w64_map_images`), `tests/ios/test_disk_memory64.py` |
| Unity's C# heap: in files, and its empty blocks returned at a full collection | `docs/UNITY.md` (9), `tools/unity_patches/unity-2022.3-mbe/34-return-empty-blocks.patch`, `35-heap-in-files.patch`, `w64/disk_memory.c` (`w64_heap_take`), `tests/ios/test_unity_empty_blocks.py` |
| A list of what a Direct3D 11 game's memory goes to, in the log (`W64_MEMORY_LIST`) | `w64/d3d11_list.h`, `docs/IOS.md` |
| Large Direct3D 11 buffers that only the GPU writes, in files | `w64/d3d11.m` (`filed`), `tests/ios/test_filed_buffers64.py` |
| Direct3D 11 textures that nothing uses, also those a game draws into: moved to files, and back when something uses them; new ones that start there | `w64/d3d11_park.h` (`shelf_part`, `park`, `can_move`, `start_in_file`, `on_hand`, `put_away`, `short_of_memory`), `w64/d3d11.m` (`viewtex`, `part_shown`, `newtex`, `copysub`, `upload`), `tests/ios/test_parked_textures64.py` |
| Very large Direct3D 11 and 12 textures that fill up in parts (virtual texturing), with memory only for what was written | `w64/d3d11_tiles.h` (`tiles_new`, `tiles_give`, `written`), `w64/d3d11.m` (`upload`, `copysub`), `w64/d3d12.h` (`tiles12`, `written12`), `tests/ios/test_large_textures64.py` |
| Large textures kept at half their size where memory is short, in Direct3D 11 and 12 | `docs/IOS.md` (Large game engines), `w64/d3d11.m` (`half_size`), `w64/d3d12.h` (`half12`, `level12`), `tests/ios/test_half_textures12.py` |
| Large Direct3D 12 buffers: memory of their own that goes with them, moved to files while nothing uses them, and every way in which a program names one | `w64/d3d12_lots.h` (`large_more`, `large_who`, `lot_take`), `w64/d3d11_tiles.h` (`pages_give`, `pages_leave`, `tiles_wait`), `w64/d3d12_park.h` (`draws12`, `keeps12`, `named12`, `large_back`), `w64/d3d12.h` (`kept12`), `tests/ios/test_large_buffers12.py` |
| Direct3D 12 textures that nothing uses: which may leave, and how they come back | `w64/d3d12_park.h` (`use12`, `back12`, `park12`, `press12`), `w64/d3d11_park.h` (`shelf_pass`), `w64/d3d12.h` (`setslot`), `tests/ios/test_parked_textures12.py` |
| Direct3D 12 textures placed in the same part of a heap, and typed views of buffers | `w64/d3d12_heaps.h`, `w64/d3d12_views.h`, `w64/d3d12.h` (`mkres_in`, `setslot`, `barr12`), `tests/ios/test_heaps12.py`, `tests/ios/test_views12.py` |
| Resolution: its menu, the sizes that every version of Direct3D, DirectDraw and Windows' own calls say a screen has, and the screen of a 32-bit game | `runtime/modes.h`, `ios/PerfMonitor.m` (`daisy_set_lines`, `daisy_lines_told`), `ios/TouchController.m` (`daisy_line_names`, `aboutLines`), `ios/desktop.h`, `tests/ios/test_modes.py`, `tests/ios/lines.m` |
| Full screen of a 64-bit game in the app | `w64/fullscreen.h`, `w64/user32.m` (`w64_ios_screen_mode`), `ios/TouchController.m` (`applyLines`), `tests/ios/test_fullscreen64.py` |
| What a Direct3D 11 object costs, how much memory a 64-bit game is told, and what Direct3D 12 resources take | `w64/d3d11.m` (`struct obj`, `mk`, `a_desc`), `w64/d3d12.h` (`QueryVideoMemoryInfo`, `memlog12`), `w64/k32.c` (`w64_memory_now`), `tests/ios/test_object_size64.py`, `tests/ios/test_memory_numbers64.py` |
| Vertices past the end of their buffer, or from a slot with nothing in it | `w64/d3d11.m` (`reach_vertices`, `d11vb`), `tests/ios/test_short_vertices64.py` |
| A Direct3D 11 job that fails on the GPU: what the log says, and drawing on | `w64/d3d11.m` (`watched`, `new_queue`), `tests/ios/test_gpu_fails64.py` |
| Objects that a game lets go of while they are set, and buffer slots with nothing in them | `w64/d3d11.m` (`c_release`, `reap`, `bindstage`), `tests/ios/test_bound_release64.py` |
| A picture that flashes in a 64-bit Direct3D 11 game: record its frames while it runs and find the draw | `w64/d3d11_record.h`, `tools/record_frames.py`, `tests/ios/test_record_frames64.py` |
| How far a game may be ahead of the GPU: what a swap chain gives it to wait for | `docs/IOS.md` (How far a game may be ahead of the GPU), `w64/frame_latency.h`, `tests/ios/test_frame_latency64.py` |
| How shaders round what they write: a number that is too large becomes the format's largest, on iOS too | `tools/msc12/target_os.c` (`compat`), `tools/build_dx11lib.py` (`maths`), `tools/ios_shaderlib.py` (`rounds`), `runtime/small_formats.h` (shaders made on the device), `tests/ios/test_rounding12.py`, `tests/ios/test_small_formats.py` |
| Something that Direct3D 12 draws wrong on one device: the results of every step of two frames, and the first with broken numbers | `w64/d3d12_record.h`, `tools/read_steps.py`, `ios/TouchController.m` (`record`), `tests/ios/test_record12.py` |
| A program's splash window: its picture, and which windows keep their own size in the app | `w64/draw.h` (`DrawStateW`), `w64/user32.m` (`apart`), `tests/ios/test_splash64.py` |
| What a game on a Mac is told is attached: the mouse and keyboard of raw input, and whether player one has a gamepad | `docs/IOS.md` (On a Mac, Touch controller), `w64/raw_devices.h`, `ios/TouchController.m` (`offered`), `tests/ios/test_attached.py` |
| The mouse as pointer messages, for a program that asks for them (`EnableMouseInPointer`), as Unity 6 does | `w64/mouse_pointer.h`, `w64/win.h` (`fix`, `take`), `tests/ios/test_mouse_pointer64.py` |
| The window that raw input goes to | `w64/user32.m` (`RAW_TO`), `tests/ios/test_raw_input64.py` |
| How threads of a program wait for each other and are woken (events, semaphores, mutexes, `WaitOnAddress`) | `docs/IOS.md` (Threads that wait), `runtime/parking.h`, `w64/k32.c` (`wait_locked`, `signal_object`), `runtime/sys_more.c`, `tests/ios/test_waits64.py` |
| Pausing threads of a 64-bit program, as a garbage collector does | `docs/IOS.md` (Paused threads), `w64/k32.c` (`SuspendThread`, `GetThreadContext`), `tests/ios/test_pauses64.py` |
| Threads that call `SwitchToThread` or `Sleep(0)` in a loop | `docs/IOS.md` (Threads that give their turn away), `runtime/yield.h`, `tests/ios/test_yield.py` |
| Packed instructions that become one or a few ARM64 ones (`pshufb`, packs, blends, `pmovmskb`) | `docs/IOS.md` (Packed instructions), `pe2mac/lift_a64.py` (`tops`, `pack`, `blendv`), `tests/ios/test_lane_ops.py`, `tests/arm64/certify.py` |
| Math with single numbers in SSE registers: the lanes above them, comparisons, constants, and registers that a fault finds in the host's | `docs/IOS.md` (Math with single numbers), `pe2mac/lift_a64.py` (`low`, `lanes_alive`, `lanes_zero`, `cond`, `nearby`, `placed`), `runtime/arm64/pinned.h` (`a64_late`), `w64/fault_rows.h`, `tests/ios/test_scalar_math.py`, `tests/arm64/fault64.c` |
| Slim reader/writer locks (`SRWLOCK`) of 64-bit games | `docs/IOS.md` (Slim locks), `w64/slim_lock.h`, `w64/k32.c` (`SleepConditionVariableSRW`), `tests/ios/test_slim_locks64.py` |
| Lists that threads share through Windows (`InterlockedPushEntrySList`) and how many entries they hold | `w64/gap.c`, `runtime/sys_more.c`, `tests/ios/test_slist.py` |
| The DirectInput mouse of a 64-bit game | `w64/dinput.c`, `w64/user32.m` (`rawpush`), `tests/ios/test_dinput_mouse64.py` |
| What a game keeps on a Direct3D object (`SetPrivateData`) | `w64/private_data.h`, `w64/d3d11.m`, `w64/d3d12.h`, `tests/ios/test_private_data64.py` |
| Which formats Direct3D 11 says can be on a screen | `w64/d3d11.m` (`CheckFormatSupport`), `tests/ios/test_display_formats64.py` |
| Direct3D 11 deferred contexts, and `D3DGetInputSignatureBlob` | `w64/d3d11_deferred.h`, `w64/d3d11.m`, `w64/d3dreflect.c`, `tests/ios/test_deferred64.py`, `tests/ios/test_signature64.py` |
| Where the Mac's pointer is when a game takes the mouse, lets it go, moves it or no longer has it in its window | `w64/mac_place.h`, `w64/mac_pointer.h` (`mac_back`), `ios/CatalystMouse.inc` (`pointerBack`), `tests/ios/test_mouse_place64.py` |
| A game's full screen and its window on a Mac: which one it asks for, what the person chose, the shape of the first window, and bars | `docs/IOS.md` (On a Mac), `ios/MacWindow.m`, `ios/MacAsks.h`, `w64/user32.m` (`w64_ios_shown`, `own_shape`), `ios/user32_uikit.m` (`pe2_shown`), `tests/ios/test_mac_window.py`, `tests/ios/window.sh` |
| A game's picture below the title bar of its window on a Mac | `ios/GameArea.h`, `ios/AppHost.m`, `ios/AppHost64.m`, `tests/ios/test_game_area.py` |
| A mouse button that stays down in a 64-bit game after switching back to it | `w64/mac_pointer.h` (`mac_watch`), `w64/user32.m` (`buttons_up`), `tests/ios/test_mouse_release64.py` |
| A 64-bit game in a Mac Catalyst app | `docs/IOS.md` (On a Mac), `w64/mac_pointer.h`, `w64/picture.h`, `tools/port_setup.py` |
| Addresses a 64-bit game reserves | `w64/k32.c` (`VirtualAlloc`, `va_snug`), `w64/vm_free.h`, `tools/unity_regions.py`, `tests/ios/test_few_addresses64.py`, `tests/ios/test_regions64.py` |
| Running a 64-bit game on a Mac with an iPhone's addresses and memory limit (`W64_PHONE=1`) | `docs/IOS.md`, `w64/like_phone.h`, `w64/a64glue.c`, `tests/ios/test_few_addresses64.py` |
| Large reservations of a 64-bit game when addresses are few, and the list of its blocks | `w64/k32.c` (`va_lend`, `va_back`, `va_slot`, `va_home`), `w64/disk_memory.c` (`w64_lent`, `w64_map`, `w64_gap_take`, `w64_elsewhere`, `w64_spare_take`, `w64_spare_back`), `w64/vm_free.h`, `tests/ios/test_few_addresses64.py` |
| What threads of a 64-bit game have not used of their stacks, and the fault tables that stay in its library's file | `w64/a64glue.c` (`a64_stacks_lend`, `stack_back`, `take_images`), `w64/fault_rows.h`, `tests/ios/test_thread_stacks64.py`, `tests/ios/test_rows64.py` |
| Room to load a game's library while 64-bit addresses are held | `w64/places.h`, `w64/a64glue.c`, `ios/Library.m` (`room`), `tests/ios/test_places64.py` |
| How large a game's code is on an iPhone: unwind tables and names left out, module images in a file beside it | `docs/IOS.md` (Many games in one app), `tools/guest_archive.py`, `tools/build_library.py` (`images_apart`, `names`), `w64/a64glue.c` (`w64_images_from`), `ios/GameSign.m` (`copyHashed`), `tests/ios/test_modules64.py` |
| D3D9, Metal and audio | `runtime/d3d9_device.m`, `runtime/d3d9_draw.m`, `runtime/d3d9_shader.c`, `runtime/d3d9_ff.c`, `runtime/dsound.c` |
| Windows Media videos | `ios/WmvReader.m`, `tools/movies.py`, `docs/IOS.md` |
| Opening and saving files with the picker of iOS, in Mac, 32-bit and 64-bit games | `docs/IOS.md` (Opening and saving files), `runtime/file_panel.h`, `macios/kit/Things.m` (`NSSavePanel`), `w64/menu.h` (`filepanel`, `ofn`), `ios/user32_uikit.m` (`chooseFile`), `runtime/support.c` (`win2host_raw`), `tests/ios/test_file_panel.py`, `tests/ios/files_game.sh` |
| Leaving the app, coming back, and interrupted sound | `ios/Background.m`, `runtime/Background.h`, `tests/ios/test_background.py` |
| Performance HUD, frame logs and their report | `ios/PerfMonitor.m`, `tools/perf_report.py` |
| Apple's Metal HUD, on and off while a game runs, and loaded only when someone wants it | `docs/IOS.md` (Performance), `ios/PerfMonitor.m` (`daisy_metal_hud`, `hudFirst`), `tests/ios/perf_monitor.m` |
| Which control a finger gets: a button before a stick that floated there, also while the pad is faded | `docs/IOS.md` (Touch controller), `ios/TouchController.m` (`keyAt`, `reach`, `hitTest`), `tests/ios/touch_ui.m` (`checkPad`) |
| Functions of Windows that took long, and who had a lock, in the log | `docs/IOS.md` (Performance), `runtime/slow.h`, `ios/PerfMonitor.m` (`watchSlow`, `printSlow`), `w64/a64glue.c` (`a64_next`), `runtime/arm64/glue.c` (`call_native`), `tests/ios/test_slow_log.py`, `tests/ios/test_dispatch64.py` |
| Frame Rate (Auto, 30, 40, 60, 120, Uncapped), and the refresh rate a game is told | `ios/PerfMonitor.m` (`daisy_show`, `pace`, `noRoom`, `daisy_picture_due`, `daisy_refresh`), `runtime/refresh.h`, `docs/IOS.md`, `tests/ios/lines.m` |
| Fades and moves of the controls over a game, in steps and without an animation of iOS, which makes an iPhone show pictures late | `docs/IOS.md` (Performance), `ios/Ease.h`, `ios/TouchDeck.m` (`daisy_ease`), `ios/PerfMonitor.m` (`lateReady`), `tests/ios/touch_ui.m` (`checkEases`) |
| Draw First: the class of the thread that shows the pictures (a test, off by default) | `docs/IOS.md` (Performance), `ios/PerfMonitor.m` (`takeTurn`), `runtime/threads.h`, `tests/ios/lines.m` |
| Room and menus in the settings on a Mac | `ios/PadMenu.m` (`daisy_roomy`, `daisy_menu_of`), `ios/TouchController.m` (`settings`) |
| Control profiles, the games they are for, and their pages | `docs/IOS.md` (Control profiles), `ios/ControlProfiles.m`, `ios/ControlsUI.m`, `tests/ios/test_control_profiles.py` |
| Changing between two profiles in a game, and gamepad buttons beside keys | `docs/IOS.md` (Control profiles, Quick Switch), `ios/TouchController.m` (`swap`, `makeRoom`), `ios/TouchDeck.m` (`giveWay`), `tests/ios/touch_ui.m` (`checkMixed`) |
| Which key is which, the characters keys type, and held keys, the same in Mac, 32-bit and 64-bit games | `macios/kit/Keys.m`, `ios/user32_uikit.m` (`hidToWin`, `typedWith`), `w64/user32.m` (`km`, `hid_to_mac`), `runtime/key_repeat.h`, `tests/ios/test_keyboard.py` |
| Trackpad and keyboard keys on the screen | `docs/IOS.md` (Trackpad and keys), `ios/TouchDeck.m`, `ios/user32_uikit.m`, `w64/user32.m`, `tests/ios/deck_ui.sh`, `tests/ios/deck_game.sh` |
| Virtual pad, physical controllers and pointer input | `ios/TouchController.m`, `ios/TouchState.h`, `ios/user32_uikit.m`, `w64/xpad_state.h` |

Fix shared sources or the generator. Regenerate projects in a fresh output directory to catch hidden dependencies on hand-edited projects. Preserve the Mac sandbox and the platform's existing ownership and provisioning paths. Keep game files, extracted code, recipes, profiles, credentials, logs, saves, IPAs and debug symbols out of Git.

## The Transplant folder

A person's games are in one folder, `~/Transplant` or where they moved it: `Games/<title>/{Original,Settings,Builds}`, `Cache` and `Logs`. `tools/places.py` is the only code that decides these places: use it, and write no path of your own. Never change what is in `Original`. Tests import `sandbox` first (or source `sandbox.sh`), which gives them an empty folder and stops them from using the real one.

Everyone starts fresh with this layout. Do not add code that reads older settings, folders or packages.

## Private files

`private/` holds everything about a game that must not be published: installers, game folders, zips, IPAs with their symbols, logs, mods and port work folders. Git ignores it. Keep one folder per title, `private/games/<title>`, named like its file in `games/`, and keep the table of current builds in `private/README.md` up to date. Put new game files there and not in Downloads. Never change what is in `original/` or `source/`. The one exception is a game for which the person chose **Keep Only the Zip** or **Move Game Files** in the Transplant app: see below. Git does not back this folder up: do not run `git clean -x` here, and do not remove this checkout while the folder has files in it.

### Game files and DLL compatibility

- Preserve all user-supplied game files in private staging directories under `private/games/<title>/work/`. Keep a complete, byte-for-byte baseline with the supplied filenames and relative paths. Use separate working copies for test variants.
- Exception, only for a game where the person chooses it in the Transplant app: **Keep Only the Zip** moves the unzipped folder to the Trash, also one in `original/` or `source/`, after every file was compared with the compressed zip by SHA-256. That zip is then the baseline: do not delete, replace or repack it. **Move Game Files** moves the folder and its zips after the copy was checked. Never do either on your own, and never delete a game folder permanently. `kept.json` in the port folder says that only the zip is kept. Use `tools/port_setup.py restore <port folder>` when you need the folder.
- Support compatibility testing with original, modified, and user-provided DLLs. Do not silently exclude, replace, or substitute supplied libraries during staging, translation, packaging, or loading. Disclose any change and its reason, including when automatic discovery skips a DLL or a native runtime implementation takes precedence.
- Record technical incompatibilities in the private port record. Identify the build, the DLL variant tested, which implementation actually loaded, and the observed failure. Label previous exclusions, substitutions, and workarounds as decisions for those tests. Document permanent project requirements separately and explain their basis.

## Build and test

Use Apple silicon, Xcode and Python with Capstone. IPA export needs Python 3.11+. The installed DAISY app includes a compatible interpreter. A trusted `port.args` contains one argument per line, starting with the EXE and either the complete DLL list or `--auto`. Run from the checkout root.

```bash
py=/Applications/DAISY.app/Contents/Resources/py/arm64/bin/python3
"$py" -I -B tools/build_ios.py --help
python3 -B -m unittest discover -s tests/ios -v
PYTHON="$py" tests/ios/ports.sh
```

The SDK smoke test builds both PE formats for both SDKs, checks the device archives and rejects simulator packaging. Use `tests/ios/touch_ui.sh <booted-UDID>` for UIKit routing, simultaneous input and log recovery. For shared PE32 runtime changes run the Mac fixtures listed at the end of the porting guide. Use the bundled 64-bit Counter demo for a standalone GUI check.

- Compile with the correct SDK for each target. PE32 `--sdk both` emits separate projects. PE32+ emits one dual-SDK project. `--device-family universal` controls phone and tablet support.
- Build a game of the library with `tools/port_setup.py build <Transplant folder>/Games/<title>/Settings --for mac`, `--for library` or `--for iphone`. The person can then follow the build in the Transplant app. The tools below do not show there.
- Keep build improvements in sync between Mac and iPhone or iPad. When you make one faster, safer or clearer, do the same for the other in the same change, for 32-bit and 64-bit games. This covers caching, progress, error messages and shader handling. Prefer one shared function over two copies, such as `compile_guest` in `tools/buildcache.py`, which compiles translated code for both. If it cannot apply to one of them, say why in the commit.
- After a change in `ios/`, `runtime/` or `w64/`, use `tools/rebuild_ios.py <project folder> build` on the existing project, 32-bit or 64-bit. It keeps the translated game. When switching DLL variants, verify that cached translations match the selected files. Retranslate affected modules when guest code, translation options, module addresses or the translator change. After a CPU header change use Build Again to recompile affected guest code from cached translations. Keep the header check in `rebuild_ios.py` because that tool links existing objects.
- Use `--external-data` for repeated device installs of a large game. Keep the bundle ID, signing team and `--name` so the imported files survive.
- Use `--shader-recipes` for captured PE32 D3D9 workloads. Keep on-demand compilation for unseen variants. Preserve the encoder and earlier transient allocations when a draw fills a buffer.
- Preserve XInput player one when the overlay fades. Route touches between controls to the game. Confirm the guest reads input and changes state. Test a physical controller separately.
- Use a fresh simulator or unique bundle ID for experiments. Preserve existing installs, settings and saves. Compare the same interactive scene on a real device before drawing performance conclusions.
- Report project generation, compilation, archive verification, simulator launch and physical gameplay as separate milestones. Keep build IDs and matching dSYMs for crash reports. An unsigned IPA needs local signing.

## Current performance question

On an iPhone with an A20 Pro, the engine that keeps guest registers in host registers holds L.A. Noire at its own 30 fps limit in busy streets, and Lawn Mowing Simulator at 53 to 60 fps at 720p. Neither has been measured in a session long enough to warm the phone. Do that first: read the log with `tools/perf_report.py` and its build's symbols, and look for a rate that falls as the heat level rises.

At 1080p graphics are the limit. Frame Rate Auto settles on 30 fps in Lawn Mowing Simulator, although the first frames after the drop had room for 40. GPU time then rose while the processor's work fell, so either the scene changed or iOS lowered the GPU's clock to fit the longer frame. If it is the clock, Auto reads that as no room and never tries 40 again. Test 40 by hand over the same scene before changing `daisy_next_rate`. Keep the experiment general and preserve a baseline for comparison.

## Tasks

Open work is tracked in `backlog/` with [Backlog.md](https://github.com/MrLesk/Backlog.md) (`npm i -g backlog.md`). Run `backlog board` in a terminal, or `backlog browser` for the board in a browser. Tasks are committed and public, like the code. Keep account details, local paths, game files and anything else about a private port in its port record. `remote_operations` is off because `origin` is the upstream project in the original workspace.

<!-- BACKLOG.MD GUIDELINES START -->
<!-- backlog.md-instructions-version: 1.55.3 -->
<CRITICAL_INSTRUCTION>

## Backlog.md Workflow

This project uses Backlog.md for task and project management.

**At the beginning of each conversation in this project, run `backlog instructions overview` before answering or taking action. Re-read it only if you have not read it yet in the current conversation.**

Use the overview to decide whether to search, read, create, or update Backlog tasks.

Before task lifecycle actions, read the matching detailed guide:
- `backlog instructions task-creation` before creating or splitting tasks
- `backlog instructions task-execution` before planning, changing status or assignee, adding a plan or implementation notes, or implementing task work
- `backlog instructions task-finalization` before checking acceptance criteria, writing final summaries, or moving tasks to terminal statuses

Use `backlog <command> --help` before running unfamiliar commands. Help shows options, fields, and examples.

Do not edit Backlog task, draft, document, decision, or milestone markdown files directly. Use the `backlog` CLI so metadata, relationships, and history stay consistent.

</CRITICAL_INSTRUCTION>
<!-- BACKLOG.MD GUIDELINES END -->
