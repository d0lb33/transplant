---
id: TASK-52
title: Prepare shader model 5 shaders from Unreal Engine's archives
status: To Do
assignee: []
created_date: '2027-01-01T07:24:00Z'
labels:
  - shaders
dependencies: []
references:
  - tools/dx12_library.py
  - tools/dx12_own.py
priority: high
type: enhancement
ordinal: 47000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Unreal Engine games can give Direct3D 11, and Direct3D 12 in its SM5 mode, shaders in the older form (DXBC) that lie in the archives of the engine. A build reads DXIL from these archives, but not DXBC. On an iPhone or iPad such a game has no shaders for Direct3D 12, and Direct3D 11 makes them while the game runs, on its first start.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A build finds the DXBC shaders in Unreal Engine's archives and says how many
- [ ] #2 They are prepared for each Direct3D version that the game can use, by the same rule as for Unity
- [ ] #3 A small archive made by the tests covers both forms
<!-- AC:END -->
