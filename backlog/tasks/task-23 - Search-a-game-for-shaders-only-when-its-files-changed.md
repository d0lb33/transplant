---
id: TASK-23
title: Search a game for shaders only when its files changed
status: Done
assignee: []
created_date: '2026-12-30T04:05:00Z'
updated_date: '2026-12-30T04:08:00Z'
labels: []
dependencies: []
priority: high
type: bug
ordinal: 23000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A build with a file set searched the whole game for shaders each time and wrote a new game zip, though nothing had changed. The libraries that the game lacks were stored again by every build, so their dates were new and the game looked changed.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 A second build of an unchanged file set neither searches nor writes a zip
- [x] #2 File sets of a game share the Direct3D 12 shaders of the same archives
- [x] #3 A changed archive, tool or system still makes them again
- [x] #4 Moving the game to a drive that keeps dates less exactly does not start a search
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
1. Keep a stored library that is already right. 2. Go by the archives for Direct3D 12. 3. Take the result of another file set. 4. Build a large game twice.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Two builds in a row of a 32 GB game with a file set: the second had no search and no new zip. Tests in test_port_setup.py and test_variants64.py; the one for dates fails without the fix. The full test set was not run.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
A stored library that is already right keeps its date, so an unchanged file set no longer looks like a new game. Direct3D 12 shaders go by the game's archives and are shared between file sets. The build after a search took 71 s instead of about 3 min 45 s.
<!-- SECTION:FINAL_SUMMARY:END -->
