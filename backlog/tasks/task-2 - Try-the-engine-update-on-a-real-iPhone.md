---
id: TASK-2
title: Try the engine update on a real iPhone
status: In Progress
assignee: []
created_date: '2026-12-29T00:26:00Z'
updated_date: '2027-01-01T14:55:00Z'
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
- [x] #1 The trial app, installed with a sideloader, signs the update with the certificate that was added and runs it at the next start
- [x] #2 A game runs on the updated engine on the device
- [ ] #3 It is known what happens when the app is signed again after an update
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Works on a real iPad (January 1, 2027): logs show the app taking three engines in a row as updates, signing each with the added certificate in about 0.01 s, starting again by itself, and running a 64-bit Direct3D 12 game on the newest. Updates have been the usual way to bring the app up to date since, without a new IPA. Criterion 3, what happens when the app is signed again after an update, has not been seen in a log yet.
<!-- SECTION:NOTES:END -->
