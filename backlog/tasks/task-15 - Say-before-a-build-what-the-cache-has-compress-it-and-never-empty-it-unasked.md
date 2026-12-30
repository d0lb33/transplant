---
id: TASK-15
title: Say before a build what the cache has, compress it, and never empty it unasked
status: In Progress
assignee: []
created_date: '2026-12-30T01:22:00Z'
updated_date: '2026-12-30T03:24:00Z'
labels: []
dependencies: []
priority: high
type: feature
ordinal: 15000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
People could not tell before pressing Build whether it would take two minutes or an hour, and the cache removed the oldest pieces by itself when it was full.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 The app says beside Build how much of the next build is kept, why not if it is not, and about how long it takes
- [x] #2 The estimate takes less than a second
- [x] #3 Nothing is deleted from the cache unless the person chooses it, and the app asks before a build goes over the limit
- [x] #4 Objects, module images and Unity images are kept compressed and are checked when they come back
- [x] #5 A full build of a large game reuses its pieces the next time, as the estimate said
- [ ] #6 The full test set passes
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
1. Compress in buildcache.put. 2. List what each build used. 3. Forecast from the lists. 4. Show it, ask when the cache is nearly full.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
The first full build of a very large game with kept functions failed at its last step: a helper that is written after the kept functions was assembled in the section of the jump table before it, and a call does not reach from there to 1 GB of code. Every function now names its section (START in tools/guest_parts.py), and test_guest_parts.py checks it with a helper that has a jump table. The names of kept functions depend only on the part of guest_parts.py that shapes them, so this and later changes of how a file is put together keep them.

A build of a game with 459 modules took all 2,468 compiled files from the cache, as the estimate said.
<!-- SECTION:NOTES:END -->
