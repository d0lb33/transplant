---
id: TASK-16
title: 'Storage page: what each game takes, and where it is'
status: In Progress
assignee: []
created_date: '2026-12-30T01:22:00Z'
updated_date: '2026-12-30T03:24:00Z'
labels: []
dependencies: []
priority: medium
type: feature
ordinal: 16000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Game files, zips, builds and the build cache of a game are in several folders, and nothing showed how large each is or where.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A Storage page shows a ring of everything by kind, each game's share, and the disk
- [ ] #2 Every part can be shown in Finder
- [ ] #3 A game's own page has the same list
- [ ] #4 Files that macOS shares between copies count once
- [ ] #5 The full test set passes
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
1. tools/storage.py measures. 2. Storage.swift shows it. 3. Pictures in light, dark, small and large.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Merged at the user's word before the last full test run was finished.
<!-- SECTION:NOTES:END -->
