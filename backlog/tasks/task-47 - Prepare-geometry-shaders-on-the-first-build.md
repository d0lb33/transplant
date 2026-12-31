---
id: TASK-47
title: Prepare geometry shaders on the first build
status: Done
assignee: []
created_date: '2026-12-31T17:45:00Z'
updated_date: '2026-12-31T18:08:00Z'
labels: []
dependencies: []
priority: high
type: bug
ordinal: 43000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A draw with a geometry shader needed a run of the game on a Mac and a second build, because the merged shader held one vertex layout and, in Direct3D 12, one root signature. Grass and similar effects were missing until then. Make them from the game's files for any layout and root signature.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Direct3D 11 geometry shaders in a game's files work for any vertex layout on the first build
- [x] #2 Direct3D 12 geometry shaders in Unreal Engine's archives work for any vertex layout and root signature on the first build
- [x] #3 Tests compare the picture with the form made for one layout, in both versions of Direct3D
- [x] #4 A Unity game shows its grass after one build from no shaders
- [x] #5 The README states the goal that games work on the first build
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
tools/geometry.py pairs the vertex and geometry shaders in the game's files and makes one form for any vertex layout, and in Direct3D 12 also for any root signature. The app fills in a row for each vertex input per draw. Recorded layouts still go into the next build and are used first. Also fixed: a geometry shader without a loop drew wrong triangles or none as a mesh shader, because Metal's compiler got corner numbers it knew beforehand; the counters now start at a value it reads. Merged shaders are made again when the merge tools change. Checked with a Unity game built from no shaders (15 of 15 pairs, its grass shows) and with Satisfactory without its recordings (37 of 37, and its five recorded combinations work with their own root signatures). Limits are in docs/IOS.md, Geometry shaders. Not run on an iPhone or iPad yet.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
Geometry shaders in a game's files work on the first build in Direct3D 11 and 12, for any vertex layout and root signature.
<!-- SECTION:FINAL_SUMMARY:END -->
