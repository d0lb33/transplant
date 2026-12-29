---
id: TASK-9
title: Find native plug-ins of 64-bit Unity Mono games
status: Done
assignee:
  - '@codex'
created_date: '2026-12-29T04:43:00Z'
updated_date: '2026-12-29T04:45:00Z'
labels: []
dependencies: []
ordinal: 9000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Use managed imports and Burst evidence to find native libraries for Mac and iOS while preserving provider choices.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 A managed import without a DLL suffix brings in the correct x64 plugin and its dependencies
- [x] #2 Burst and provider choices are covered by independent fixtures
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
Read managed metadata for the selected Unity player, follow the existing graph, test selection and compare with a private installation.
<!-- SECTION:PLAN:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
Read CLI imports and Burst names for the selected player. Keep native provider choices and follow plug-in dependencies. All 23 library tests pass with Capstone. A private scan found 16 additional native libraries.
<!-- SECTION:FINAL_SUMMARY:END -->
