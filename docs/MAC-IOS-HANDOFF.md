# Bringing Mac game support into Transplant

Start from `experimental/macos` through `806e43d`. Read `AGENTS.md` and
[the Mac porting guide](MAC-ARM64-IOS.md). The goal is for someone with a
supported Mac game to drop it into Transplant, choose **Build**, send one
`.transplant` file and play it in the existing iPhone or iPad library.
Keep control design for a later pass.

**The biggest release blocker is reproducibility.** A clean checkout has
the converters and tests, but no game profiles. Today's working builds
depend on a trusted local registry, release-specific code and SDK libraries
prepared outside Git. The desktop app also runs tools from its checkout.
Start by reproducing a build without relying on the developer's private tree.

## What already works

| Stage | Code and behavior |
|---|---|
| Drop and save | `app/transplant/{LibraryView,Port,GamePage,SendSheet}.swift`, `tools/{port_setup,port_config,mac_port}.py`. Match the executable or archive digest. Save the profile and source architecture. Mac games use the library target with assets inside. |
| Apple silicon | `tools/mac_game.py` relinks the ARM64 slice for iOS. Universal inputs use a private copy. Classic dyld fixups and usable function names are required. Matching DWARF can supply names. General AppKit, arm64e and chained fixups remain unsupported. |
| Intel | `tools/mac_intel.py`, `pe2mac/macho64.py`, `runtime/m64/` and `macios/Intel.c` translate x86_64 ahead of time. Inspect callback, C++ ABI and import coverage for each release. Keep CPU JIT off. |
| Graphics | SDL2, custom UIKit window adapters, SDL3 with MoltenVK and SDL3 with direct Metal. The Metal adapter needs no Vulkan kit. The game still needs compatible GPU features and texture formats. |
| Transfer and launch | `tools/mac_port.py` writes unsigned `game.dylib`, `Frameworks/MacGame.dylib` and assets. `ios/Library.m` handles compatibility, signing and loading. `ios/AppHost.m` enters the adapter. Preserve the `-mac1` ABI suffix, Windows ABI and existing certificate, ownership and save paths. |

## Suggested order of work

1. **Integrate in a separate worktree.** Compare with the current main
   branch before merging. Review desktop library selection, saved port
   migration, snapshots, build scripts and `tools/port_setup.py` together.
   Preserve Windows game discovery and existing library entries.
2. **Prove a clean build.** Start with a small redistributable fixture.
   Automate pinned SDL, Vulkan and Intel kit preparation for each SDK,
   using `tools/mac_intel_kit.py` where applicable. Key caches by toolchain,
   SDK and input versions. Report missing dependencies before a long build.
   Verify a new user can locate the tools with the shipped desktop setup.
3. **Define the profile installation and update path.** Keep private
   profiles, game files, patches, symbols and credentials out of Git.
   Move reusable code into reviewed adapters. Treat local Objective-C
   sources and build instructions as trusted code. Never compile a profile
   from a dropped game. Check hashes again at build time. Explain whether
   a failure means an unknown release, missing assets, missing dependencies
   or an unsupported binary. Preserve the last good package on failure.
4. **Fix source labels and compatibility messages.** `GamePage.swift`
   currently labels every Mac game summary ARM64 and `ios/LibraryUI.m`
   says Apple silicon for Intel sources too. Carry the source architecture
   into package metadata with a fallback for existing packages. Both
   produce ARM64 code. Test older receivers and builds for the wrong SDK.
5. **Verify launch and updates.** Audit omitted imports, which can crash
   if called. Preserve the conversion log, UUIDs and symbols. Verify both
   signatures, interrupted transfers, failed imports, replacement, saved
   data and cold relaunch. Test an ordinary Windows package in the same
   library. Keep supported releases explicit in the UI and documentation.

## Evidence to collect before changing release status

Run on Apple silicon with Xcode and Python 3.11+ with Capstone. Use an
isolated simulator and separate simulator and device output directories.
The library build replaces an existing package of the same name.

```sh
python3 -B -m unittest discover -s tests/ios -p 'test_mac*.py' -v
python3 -B -m unittest discover -s tests/ios -v
tests/ios/mac_arm64/run.sh "$simulator_udid"
app/transplant/build.sh --test "$fresh_output"
```

The snapshot command builds the test app. Run it separately against a test
library. Exercise drop, build, reopen, send, import, launch and update. Test
native and translated releases that share a filename. Include a changed
binary and a missing dependency. See `tests/ios/test_mac_port.py`,
`tests/mac64/abi_test.m`, `tests/ios/game_sign.m` and `tests/ios/nearby.sh`.

Record generation, both SDK builds, archive verification, local transfer,
simulator interaction and physical gameplay separately. Obtain explicit
permission before accessing a physical device. On approved hardware check
the first interactive scene, memory pressure, backgrounding, reloading
and sustained frame times. Publish only the results actually verified.
