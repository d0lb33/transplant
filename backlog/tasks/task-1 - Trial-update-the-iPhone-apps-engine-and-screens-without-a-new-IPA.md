---
id: TASK-1
title: 'Trial: update the iPhone app''s engine and screens without a new IPA'
status: Done
assignee: []
created_date: '2026-12-29T00:11:00Z'
updated_date: '2026-12-29T00:26:00Z'
labels:
  - engine-updates
  - ios
dependencies: []
priority: high
ordinal: 1000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Every change to the runtime or the screens needs a new IPA, which the person has to install with a sideloader, and then packages that fit it. Games already arrive as unsigned libraries that the app signs on the device. If the rest of the app can arrive the same way, one press on the Mac could update everything. This trial answers whether it can, before any of it is designed.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 A small starter opens the whole app (screens and both runtimes) from one library, in a simulator
- [x] #2 A second version of that library, signed by the first with the same code as games, runs at the next start without a change to the installed app
- [x] #3 A 32-bit and a 64-bit test game run in the updated app
- [x] #4 A damaged or missing update falls back to the library that came with the app
- [x] #5 It is written down what still needs a new IPA, and what only a real device can show
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
1. Build the library app as one dynamic library with an entry point. 2. Put a small starter in its place. 3. Sign a second version with ios/GameSign.m and start again. 4. Break the update on purpose. 5. Run the games of tests/ios/library.sh.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
How: MACH_O_TYPE=mh_dylib, _mh_execute_header defined as _mh_dylib_header (w64/a64glue.c, w64/loader.c, runtime/w32glue.m), the stack size on the starter. The starter must link the system frameworks of the engine, or iOS loads them late and the start takes too long. The engine is 7.8 MB, the starter about 52 KB.

Still needs a new IPA: the starter, and what iOS reads from the app itself (icon, launch screen, Info.plist with permissions, file types and links, entitlements, lowest iOS version). Everything else, also pairing, transfers and the signer, is in the engine. Packages of games still have to fit the engine (runtime/library_version.json).

Only a device can show: whether iOS accepts the engine signed there, as it does games; room for addresses on an iPhone; what happens after the app is signed again with another certificate (the starter should fall back and the engine sign the update again).
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
It works in a simulator (iOS 27.2). Engine 1 signed engine 2 in 0.09 s and the next start ran it, with the installed files unchanged. A cut-off update and one that did not live long enough both fell back to the built-in engine. tests/ios/library.sh passed with the split app, and a 32-bit and a 64-bit game drew their frames on engine 2. No change to the project yet.
<!-- SECTION:FINAL_SUMMARY:END -->
