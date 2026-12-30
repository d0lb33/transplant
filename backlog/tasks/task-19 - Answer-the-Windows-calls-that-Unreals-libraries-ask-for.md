---
id: TASK-19
title: Answer the Windows calls that Unreal's libraries ask for
status: In Progress
assignee: []
created_date: '2026-12-30T03:24:00Z'
updated_date: '2026-12-30T03:24:00Z'
labels: []
dependencies: []
priority: high
type: enhancement
ordinal: 19000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Unreal's libraries, Microsoft's C++ runtime and an online library import Windows functions that a 64-bit program did not find here: job objects, times of the program and of idle cores, CopyFile2, text helpers and others. Two of them were called at each start.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Each function is found by name or number and tested
- [x] #2 What is not possible here fails with Windows' own code and never pretends to work
- [x] #3 A game that asked for job objects gets an answer
- [ ] #4 The full test set passes
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
1. List what the log says is missing, by library. 2. Add it to w64/engines.c. 3. Test each by name. 4. Build the game again and read its log.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
tests/ios/test_engines64.py passes. The program itself makes no unanswered call at its start any more; Media Foundation and PrintWindow are still not there. Merged before a full test run was finished.
<!-- SECTION:NOTES:END -->
