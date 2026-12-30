---
id: TASK-18
title: A file set leaves out most of an Unreal game
status: In Progress
assignee: []
created_date: '2026-12-30T02:58:00Z'
updated_date: '2026-12-30T03:24:00Z'
labels: []
dependencies: []
priority: high
type: bug
ordinal: 18000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A build with a file set dropped every library that asks for one that is not there, and all that need it: 41 in one Unreal game, with its Direct3D 12 module and the game itself. The program then stopped at a plug-in that could not be loaded. A build without a set keeps them.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 A file set has every library that a build without one has
- [x] #2 What is missing is named in the preview, and files that the person added or chose stay strict
- [x] #3 The game gets past the plug-in that could not be loaded
- [ ] #4 The full test set passes
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
1. Carry which libraries were found by themselves in the plan. 2. Let only those miss an import. 3. Build the game and start it.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
The game built with its file set loads the plug-in and its modules. It still ends early: see TASK-19. Merged before the last full test run was finished.
<!-- SECTION:NOTES:END -->
