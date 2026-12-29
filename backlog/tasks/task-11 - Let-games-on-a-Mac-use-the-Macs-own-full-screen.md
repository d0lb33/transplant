---
id: TASK-11
title: Let games on a Mac use the Mac's own full screen
status: In Progress
assignee:
  - '@claude'
created_date: '2026-12-29T21:53:00Z'
updated_date: '2026-12-29T22:31:00Z'
labels: []
dependencies: []
type: feature
ordinal: 11000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A game's full screen setting only changes the size of its picture in the app. The Mac's window does not follow, so the setting and the green button know nothing of each other. A game that starts in a window of another shape than the screen also has black bars in full screen until it starts again.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 A game that asks for full screen, by its swap chain or by a borderless window as large as the screen, puts its Mac window in full screen, and leaves it when it asks for a window
- [x] #2 Leaving or entering full screen with the green button stands until the game's own setting changes, also at the next launch
- [x] #3 The size and place of the window are the same at the next launch
- [x] #4 A game that starts with the default window has no black bars in a window or in full screen
- [ ] #5 Checked with small programs for Direct3D 9 (32-bit and 64-bit), 11 and 12, and in two installed games
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
1. One rule for all games in ios/MacFull.h: restore the window or full screen before the game starts, and follow the game's setting when it changes. 2. Report what a game asks for from swap chains, Direct3D 9 devices, DirectDraw and borderless windows. 3. Small programs for Direct3D 9, 11 and 12. 4. Try it in two installed games. Direct3D 10 is not supported, so it has no program.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
ios/MacWindow.m follows what a game asks for with every frame, from swap chains, Direct3D 9 devices, DirectDraw and windows without a frame. Checked live with tests/ios/window: Direct3D 9 in 32 and 64 bits, 11 and 12 all went to full screen and back twice. A Direct3D 11 game went both ways from its own options. Starting full screen while the app launches ended it 7 times of 8 (Unbalanced state change freezing/thawing in Catalyst); it now waits for half a second of pictures, and 9 of 9 starts were fine. macOS keeps the window's place itself. Not done: a second installed game.

tests/ios/window.sh passes for Direct3D 9 (32 and 64 bits), 11 and 12. Still open for the last criterion: a second installed game, and mouse locking in it.
<!-- SECTION:NOTES:END -->
