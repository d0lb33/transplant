---
id: TASK-8
title: Returns of translated code take many jumps in large games
status: In Progress
assignee:
  - '@claude'
created_date: '2026-12-29T03:57:00Z'
updated_date: '2026-12-29T03:57:00Z'
labels: []
dependencies: []
priority: high
type: bug
ordinal: 8000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Each file of translated code has a ret of its own that its returns jump to, so that it is near. When it optimizes, Apple's linker merges code that is the same and keeps one or two of them. In a large game most returns then need several jumps, up to nine. In a very large factory of an Unreal Engine 5 game that is about a quarter of the processor time.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 In a library of 1 GB of code the returns are one jump each
- [x] #2 Mac, iPhone and simulator builds of 32-bit and 64-bit games are linked this way
- [x] #3 The library of a large game grows by less than 1 MB
- [ ] #4 The frame rate of a large 64-bit game is measured before and after
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
1. Turn off the linker's merging in one shared option. 2. Use it wherever translated code is linked. 3. Test it with a small program and with the project of each SDK. 4. Measure a large game after a new build.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Option LINK_GUEST in tools/buildcache.py. In the iPhone library of a large game 1,805,896 of 1,805,897 returns are one jump; before, 175,212 were. It is 0.1 MB larger. tests/ios/ports.sh and library.sh catalyst pass. Not measured in a game yet.
<!-- SECTION:NOTES:END -->
