---
id: TASK-4
title: One Update button for the engine and games on a paired device
status: Done
assignee: []
created_date: '2026-12-29T00:26:00Z'
updated_date: '2026-12-29T01:07:00Z'
labels:
  - engine-updates
  - mac
  - ios
dependencies:
  - TASK-3
ordinal: 4000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Updating a device now takes several steps on the Mac: update the app, send the app, then send each game that no longer fits. The person should press one button and see one progress.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 The Mac says in one place whether anything on the device is out of date
- [x] #2 One press sends only what changed, engine first, then the games that need a new package
- [x] #3 A new IPA is asked for only when the starter or the app information changed, and the app says why
- [x] #4 An interrupted update goes on, and the device never ends with an engine that its games do not fit without saying so
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
1. The device says when its engine was made, its starter and its package version.
2. Send makes the engine first when it is not current, sends it when the device has an older one, waits for the restart, then sends the games.
3. The device page has one row that says what is out of date, with one Update button. The IPA is asked for only when the starter or the app information changed.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Checked with tests/ios/nearby.sh (engine first, then the game; not sent when it is there, too old, failed before or does not fit; games that no longer fit go along or are named) and by sending an engine and a game to the app in a simulator, which showed and fixed a standstill between two files. tests/ios/transfer.sh covers interrupted transfers.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
Send looks at the device and puts the engine first when it is older. The device's page has one row, Up to date or Update available, with one button. The IPA is offered only when the starter is too old, with the reason. docs/IOS.md, Engine updates.
<!-- SECTION:FINAL_SUMMARY:END -->
