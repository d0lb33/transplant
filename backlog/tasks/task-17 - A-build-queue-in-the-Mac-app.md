---
id: TASK-17
title: A build queue in the Mac app
status: In Progress
assignee: []
created_date: '2026-12-30T02:10:00Z'
updated_date: '2026-12-30T03:24:00Z'
labels: []
dependencies: []
priority: medium
type: feature
ordinal: 17000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Builds of several games had to be started one by one, or ran at the same time and slowed each other down. A person wants to add many before going to bed.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Build on a second game adds it to a queue, and many games can be added at once
- [ ] #2 One build runs at a time, in an order that can be changed
- [ ] #3 Nothing is asked after a game was added, and the Mac stays awake
- [ ] #4 A build that fails or is stopped does not hold up the next one, and the result of each is shown
- [ ] #5 The full test set passes
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
1. Queue.swift with the queue and its page. 2. All Build buttons go through it. 3. A test with made-up games, and pictures.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Merged at the user's word before the last full test run was finished.
<!-- SECTION:NOTES:END -->
