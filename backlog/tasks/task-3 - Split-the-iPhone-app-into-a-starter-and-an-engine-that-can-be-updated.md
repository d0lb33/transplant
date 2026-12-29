---
id: TASK-3
title: Split the iPhone app into a starter and an engine that can be updated
status: Done
assignee: []
created_date: '2026-12-29T00:26:00Z'
updated_date: '2026-12-29T01:07:00Z'
labels:
  - engine-updates
  - ios
dependencies:
  - TASK-2
priority: high
ordinal: 3000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Changes to the runtime and the screens reach a device only as a new IPA through a sideloader. With the engine as a package of its own the installed app stays the same for most updates.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 An engine package says its version, what it needs of the starter and which game packages it takes, and one that does not fit is refused with a reason
- [x] #2 The built-in engine starts when an update is damaged, closes early or was signed with an older certificate
- [x] #3 Saves, games and settings are the same before and after an update and a fallback
- [x] #4 A paused game or a running transfer is not cut off by an update
- [x] #5 Tests cover an update, a fallback and a 32-bit and a 64-bit game on an updated engine
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
1. ios/Starter.m: small, permanent program. Opens the newest engine it may, counts starts that did not finish, falls back to the built-in engine and says why.
2. tools/build_library.py builds the app as a library, puts the starter in front, and writes Transplant-N.transplantengine beside the IPA with its version, needed starter and the game packages it takes.
3. ios/Engine.m: which engine runs, taking and signing a new one, signing again after another certificate, confirming a start, restarting only when nothing is open or on its way.
4. Tests: package refusals and fallback on this Mac, both sides of the transfer, and a simulator run with a 32-bit and a 64-bit game on an updated engine.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Checked with tests/ios/test_engine_update.py (damaged, cut off, closed twice, unsigned, older, misfit), tests/ios/library.sh in the simulator (update, restart by itself, a 32-bit and a 64-bit game on it, fallback, games and saves the same) and by hand in the simulator (an update that comes while a game is paused waits until the game is closed). A real certificate can only be checked on a device: TASK-2.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
The iPhone and iPad app is a 70 KB starter and an engine. A .transplantengine file of 2.5 MB is signed on the device and runs from the next start on, and the engine in the app takes over when it does not run. docs/IOS.md, Engine updates.
<!-- SECTION:FINAL_SUMMARY:END -->
