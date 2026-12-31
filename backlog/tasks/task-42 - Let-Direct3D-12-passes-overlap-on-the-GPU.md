---
id: TASK-42
title: Let Direct3D 12 passes overlap on the GPU
status: In Progress
assignee: []
created_date: '2026-12-31T03:08:00Z'
updated_date: '2026-12-31T14:15:00Z'
labels: []
dependencies: []
references:
  - w64/d3d12_order.h
  - tests/ios/test_order12.py
type: enhancement
ordinal: 38000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A large Unreal Engine game took about 9 ms of graphics time a frame at 1080p on a Mac. Every pass waited for all earlier work of its queue, so the GPU never placed the triangles of one pass while it drew the one before, and no Direct3D 12 texture was compressed by Metal, because each one allowed views in other formats.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 A pass waits before its vertex stage only for work that can have changed what that stage uses, and a test on a GPU fails if the rule is broken
- [x] #2 Metal may compress Direct3D 12 textures that have a format of their own, and typeless ones can still be viewed in others
- [x] #3 Graphics work per frame is lower in repeated runs in turns, with the clock of the GPU counted
- [ ] #4 The picture is right while playing a large game, on a Mac and on an iPhone or iPad
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Satisfactory on a Mac, main menu, 1080p, 60 fps limit, two runs each in turns, millions of GPU cycles a frame: before 23.9 and 22.6; overlap 21.6 and 22.8; compression 22.8 and 22.6; both 21.6 and 20.4. That is about 10% less for both, from few runs that differ by up to 1.3 among themselves. Frames of the menu saved with and without overlap look the same. Not yet played with, and not yet run on an iPhone or iPad.

A copy between textures of two formats used a view that Metal does not allow for a texture it may compress. It goes through a buffer now (test_formats12). A scene of 30 passes with 100,000 small triangles each, which belongs to no game, took 10.7 ms of GPU time without overlap and 6.8 ms with it on an M5 Max.
<!-- SECTION:NOTES:END -->
