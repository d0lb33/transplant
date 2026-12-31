---
id: TASK-40
title: Leave out blended effects until their Direct3D 12 pipeline is ready
status: Done
assignee: []
created_date: '2026-12-31T00:27:00Z'
updated_date: '2026-12-31T02:08:00Z'
labels: []
dependencies: []
type: bug
ordinal: 36000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Particles and lights are often drawn without a depth test, so a draw that needs a new pipeline waits for Metal, up to 160 ms. They are only blended over a finished picture, so leaving one out until its pipeline is ready does not harm the picture.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 A blended draw without a depth test, into targets that begin anew each frame, no longer waits for a new pipeline
- [x] #2 Opaque draws, passes over the whole screen, interfaces without a depth buffer and targets that keep their picture still wait
- [x] #3 The log names the reason when such a draw waits
- [x] #4 The Direct3D 12 tests pass
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
1. Tell from the pipeline's description if it only blends over a picture. 2. Track clears and small draws in the command list. 3. Test each case with Metal held back. 4. Update docs and run the Direct3D 12 tests.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Each case is tested with Metal held back (tests/ios/test_later12.py). The 16 Direct3D 12 and pipeline test files pass. Still to do: compare the stutters in a real game.

Compared in a real Direct3D 12 game on a Mac, both from an empty shader cache: long freezes (90 ms and more) fell to about one a minute. The route and settings are in games/README.md.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
A blended draw without a depth test is left out until its pipeline is ready, if it goes into a target that begins anew each frame. All other draws still wait. The log says why a draw waited. Tested with Metal held back in test_later12.py and played in a real game.
<!-- SECTION:FINAL_SUMMARY:END -->
