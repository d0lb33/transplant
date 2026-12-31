---
id: TASK-41
title: Offer resolutions above 1080, by one rule for every version of Direct3D
status: In Progress
assignee: []
created_date: '2026-12-31T01:07:00Z'
updated_date: '2026-12-31T02:08:00Z'
labels: []
dependencies: []
type: feature
ordinal: 37000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The Resolution menu ended at 1080, each version of Direct3D had a list of screen sizes of its own, and 32-bit games ignored the setting. Nothing said which games need a restart.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 The menu offers up to the screen's own resolution
- [x] #2 Direct3D 9 to 12, DirectDraw and Windows' own calls take their sizes from one place
- [x] #3 A 32-bit game follows the setting when it starts
- [x] #4 The settings say if a game needs a restart, and what it draws now
- [ ] #5 A real game draws above 1080 on a Mac and on an iPhone or iPad
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Sizes, choices and the menu are tested (test_modes.py, lines.m, desktop.c, touch_ui.m). ports.sh builds both kinds of game for iPhone, iPad and Mac. Not yet seen in a real game.

A real game drew at 3600x2260 on a Mac. Above 1080 on an iPhone or iPad has not been tried.
<!-- SECTION:NOTES:END -->
