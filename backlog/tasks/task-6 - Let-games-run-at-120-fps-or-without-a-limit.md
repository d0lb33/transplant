---
id: TASK-6
title: Let games run at 120 fps or without a limit
status: Done
assignee: []
created_date: '2026-12-29T01:50:00Z'
updated_date: '2026-12-29T02:07:00Z'
labels: []
dependencies: []
ordinal: 6000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Frame Rate stops at 60 on Macs, iPhones and iPads, and games are told that every screen has 60 Hz.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Frame Rate offers 30, 60, 120 and Uncapped, on Mac, iPhone and iPad, before and during a game
- [x] #2 A Mac game goes past the screen's rate when uncapped; an iPhone or iPad goes up to its screen's
- [x] #3 A game is told the higher refresh rate only when the player chose more than 60
- [x] #4 Auto stays as it is
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
1. Pacing and display sync in PerfMonitor. 2. One place for the refresh rate a program is told (runtime/refresh.h). 3. Both settings screens. 4. Tests, docs, and a measured run on a Mac.
<!-- SECTION:PLAN:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
Frame Rate offers Auto, 30, 60, 120 and Uncapped before and during a game. On a Mac an uncapped game skips the pictures its screen has no time for. Games are told the higher refresh rate only above 60 (runtime/refresh.h). The settings on a Mac have roomier rows, menus and switches. Measured in two small Direct3D 9 and 11 games on a Mac. Not measured on a real iPhone or iPad.
<!-- SECTION:FINAL_SUMMARY:END -->
