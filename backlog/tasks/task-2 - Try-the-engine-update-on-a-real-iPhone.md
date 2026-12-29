---
id: TASK-2
title: Try the engine update on a real iPhone
status: To Do
assignee: []
created_date: '2026-12-29T00:26:00Z'
labels:
  - engine-updates
  - ios
dependencies:
  - TASK-1
priority: high
ordinal: 2000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A simulator loads code that nobody signed. iOS on a device wants the certificate of the app, and it is the only place where the idea can still fail. The real feature should wait for this answer.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The trial app, installed with a sideloader, signs the update with the certificate that was added and runs it at the next start
- [ ] #2 A game runs on the updated engine on the device
- [ ] #3 It is known what happens when the app is signed again after an update
<!-- AC:END -->
