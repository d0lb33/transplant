---
id: TASK-51
title: Keep a game within an iPhone's addresses, whatever its engine
status: In Progress
assignee: []
created_date: '2026-12-31T23:19:00Z'
updated_date: '2027-01-01T00:36:00Z'
labels: []
dependencies: []
priority: high
type: bug
ordinal: 46000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
An iPhone gives an app about 6 GB of addresses, and new 64-bit games keep running out of them while memory is left. Fix it for any engine, and find it on a Mac before a game goes to a device.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 A Mac build of a 64-bit game can run with an iPhone's addresses and memory limit, and the log says so
- [x] #2 A reservation made for an aligned block fits where only the aligned block does, and nothing changes for a program that uses all of it
- [x] #3 Textures moved to files take no addresses while nothing uses them, and come back as they were
- [x] #4 Tests cover each part, and the results of Unity and Unreal games under the phone's limits are recorded
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Results on a Mac with an iPhone's addresses and a limit of 3376 MB (W64_PHONE=1):
- Lawn Mowing Simulator 2 (Unity 6000, Direct3D 11): before, it stopped while loading with no addresses left, as on an iPhone. Now it reaches its company screen at 60 fps. Peak 2.7 GB, 1.8 to 2.3 GB there. Mowing was not tried.
- Satisfactory (Unreal Engine, Direct3D 12): reached its main menu at 60 fps with 2.3 GB, before the last changes to textures. No save was loaded.
Also needed: smaller regions for Unity 2022 and 6000, textures that go to files while a game loads and draws no frame, at most 24 of their files with addresses at a time, and buffers that are refused no longer end the game.
All tests and the SDK builds pass. Not tried on a device yet.
<!-- SECTION:NOTES:END -->
