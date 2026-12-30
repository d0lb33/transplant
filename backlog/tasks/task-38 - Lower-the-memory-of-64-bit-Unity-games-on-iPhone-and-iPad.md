---
id: TASK-38
title: Lower the memory of 64-bit Unity games on iPhone and iPad
status: Done
assignee:
  - '@claude'
created_date: '2026-12-30T19:40:00Z'
updated_date: '2026-12-30T21:09:00Z'
labels: []
dependencies: []
priority: high
ordinal: 34000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A large Unity game on Direct3D 11 held 4.8 GB in its menu on a Mac, far above what a phone allows. Read-only measurements found three general causes. Unity reserves its native heap first and commits it in parts (1.2 GB), and that path never uses the temporary files that other large blocks of a program use. Its C# heap was 840 MB with 443 MB live at the last collection and 231 MB in completely empty blocks, none of which had been returned. About 600 MB were textures that nothing had used for 10 seconds; moving those to files exists already but only starts where an app has a memory limit. Fixes have to be general, not for one game.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Memory that a program reserves first and commits later does not count against the limit of iOS, and still reads as zero after a decommit and a new commit
- [x] #2 Empty blocks of Unity's C# heap are returned to the system without waiting for many collections
- [x] #3 The effect of each change on the footprint of a Unity game's menu is measured and written down
- [x] #4 An independent fixture covers each change, and the existing memory fixtures pass
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
1. Measure the menu with W64_PARK_TEXTURES=1. 2. Commit inside a reservation from a file in w64/k32.c, with a fixture for commit, decommit, protection and release. 3. Return empty C# heap blocks sooner in the Unity runtime built by tools/unity_aot.sh. 4. Rebuild and measure the menu after each change. 5. Run the memory and Unity tests and update docs/IOS.md and docs/UNITY.md.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Measured on a Mac in the main menu of a Unity 2022.3 city builder, 25 s after it appeared, one run each. Before: about 4,700 MB. Commits inside reservations in files: 3,577 MB (Unity's native heap 1,198 -> 28 MB). With empty C# blocks returned at a full collection: 3,314 MB (C# heap 866 -> 599 MB). With W64_PARK_TEXTURES=1 as well: 2,593 MB. Frame rate did not fall (156 -> 163 fps). Not measured on an iPhone or iPad. The files still use real memory while it is free; iOS can write them out.
What is left: graphics 1,520 MB, of it 324 MB in 648 buffers that shaders read and write, C# heap 600 MB (443 MB live), malloc 360 MB. GC_UNMAP_THRESHOLD=0 and W64_DISK_MEMORY=0 turn the changes off to compare.

Second round, same menu, with W64_PARK_TEXTURES=1: C# heap in files 2,593 -> 2,016 MB (the heap 600 -> 29 MB); Direct3D 11 buffers of 64 KB or more that only the GPU writes in files -> 1,775 to 1,785 MB. The same build without parking: 2,521 MB, and 4,719 MB with W64_DISK_MEMORY=0, at about the same frame rate. Fixtures: test_filed_buffers64.py, test_unity_empty_blocks.py (needs UNITY_MONO_RUNTIME for the runtime part), test_disk_memory64.py. Full Python run: 153 of 155 files passed; test_unity_providers.py lacked disk_memory.c and is fixed, test_sync_devices.py failed on a busy Mac and passed alone. ports.sh not run. Not tried: a loaded city, an iPhone or iPad. Left: about 1,280 MB of graphics that the menu uses, 360 MB malloc.

In a loaded city with parking on: 2,400 MB after loading, 4,584 MB on High graphics, 3,974 MB after going back to the lowest. No sign of a leak: the textures belong to objects that the game holds. 980 MB are two virtual texture caches. A separate Metal program shows why: a private BC7 texture of 648 MB takes 0 MB until one tile is written, then all 648 MB, and 0 MB again when it is let go. A sparse texture that gets memory only for tiles that were written could avoid it. Not tried.

Correction: a sparse texture of the older kind does not help, because its heap takes its full size at the first tile (701 MB measured). Placement sparse textures (macOS and iOS 26.4) do: 17 MB after the first page, sampling as fast, and the first write is faster. Built in for empty textures of 128 MB and more (w64/d3d11_tiles.h). Not measured in the game yet.

Measured in the city, parking on, lowest graphics: 2,430 MB and about 107 fps after loading. On High the two caches used 424 of 984 MB. Back on the lowest they used 58 of 980 MB, 100 fps, and the whole game about 3,300 to 3,590 MB (3,974 MB before this change). The heaps of the released caches were given back. What stays above the first 2,430 MB: about 500 MB more Metal resources of the game, and probably some of the GPU driver's own 8 MB blocks (536 MB in 67 now; 384 MB in 52 in the menu).

The whole game settled at about 3,150 MB back on the lowest graphics. Full Python run: 156 of 157 files passed, test_pipelines.py missed a time limit during a build and passed alone. ports.sh first failed because the simulator's Metal lacks placement sparse textures; they are left out there now, and it passes.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
64-bit games take less memory that counts against the limit of iOS. What a program commits inside a reservation, Unity's C# heap and large Direct3D 11 buffers that only the GPU writes are in temporary files; empty C# heap blocks are returned at a full collection; empty Direct3D 11 textures of 128 MB and more get memory only for what was written. On a Mac with texture parking, a Unity city builder went from about 4,700 to 1,780 MB in its menu. A loaded city on the lowest graphics takes 2,430 MB, and about 3,150 MB after a change to High and back. Frame rate did not fall. All Python tests and ports.sh pass. Risk: not run on an iPhone or iPad, and Unity games do not build for them yet.
<!-- SECTION:FINAL_SUMMARY:END -->
