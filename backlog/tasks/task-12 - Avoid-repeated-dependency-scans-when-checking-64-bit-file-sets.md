---
id: TASK-12
title: Avoid repeated dependency scans when checking 64-bit file sets
status: Done
assignee:
  - '@codex'
created_date: '2026-12-29T22:59:00Z'
updated_date: '2026-12-29T23:06:00Z'
labels: []
dependencies: []
type: bug
ordinal: 12000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
One missing optional dependency can cause a large game to be scanned hundreds of times before the build reports any progress.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Keep the selected modules, order, exclusions and errors consistent while bounding repeat PE inspection and hashing.
- [x] #2 Report file-set checking progress on Mac and device builds and keep previews usable.
- [x] #3 Exercise optional dependency failures, changed inputs and progress in isolated tests.
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
1. Reuse module inspection during a single plan and check optional dependencies without repeating full scans or hashing intermediate plans. 2. Report progress through the existing build step stream. 3. Compare the full plan with the existing resolver on fixtures and a private game, then rebuild and verify the desktop bundle.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Compared complete serialized plans on a large private fixture. The same modules, order, hashes, providers and exclusion messages were produced. Verified live discovery counts and optional library progress in a signed local Mac app. The 32-bit plan does not use the optional 64-bit dependency traversal.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
Reuse PE metadata within each check and validate only new dependencies during optional retries. Hash the final selection once and report progress to both the app and external build observers. Passed 123 targeted tests and verified the restarted Mac build progressed to shader preparation.
<!-- SECTION:FINAL_SUMMARY:END -->
