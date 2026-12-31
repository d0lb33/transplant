---
id: TASK-43
title: Tell games on a Mac the truth about the mouse and the gamepad
status: In Progress
assignee: []
created_date: '2026-12-31T15:24:00Z'
updated_date: '2026-12-31T16:09:00Z'
labels: []
dependencies: []
priority: high
type: bug
ordinal: 39000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
On a Mac, 64-bit games that ask Windows for the attached mice get an empty list, and XInput always reports player one. A game that chooses its input by what is attached can hide its cursor or wait for a mouse that never comes (seen in Satisfactory).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 GetRawInputDeviceList and GetRawInputDeviceInfo describe a mouse and a keyboard to 64-bit games on a Mac
- [x] #2 On a Mac, player one is there only while a controller is connected or the on-screen gamepad is in use, also when that changes during a game
- [ ] #3 iPhone and iPad keep the on-screen gamepad as player one
- [x] #4 Tests cover both answers
- [ ] #5 Satisfactory shows its cursor on a Mac with mouse and keyboard chosen in its options
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
1. List the devices in w64/raw_devices.h. 2. Answer for player one in daisy_touch_poll, so that the interface to installed packages stays the same. 3. Tests, docs. 4. Check in Satisfactory.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Satisfactory draws its own cursor in the picture and turns the system's off, so an empty SetCursor is right there. With the fix the frame has that cursor with mouse and keyboard saved, and with Gamepad saved the game finds none attached and goes back to mouse and keyboard by itself. With the old answers and Gamepad saved it stays in gamepad mode. Open: a check with a real mouse during play, a real controller, the on-screen gamepad on a Mac, and an iPhone or iPad.

Satisfactory has three input modes in its published headers: mouse, keyboard and gamepad; mouse and keyboard; gamepad. In the second it ignores gamepads on purpose. The on-screen stick with the mouse worked in it only while the game found no mouse and left the mode unfinished. A gamepad that comes or goes during a game is now announced with WM_DEVICECHANGE: the game read none before that when the controls were turned on later. Open: the announcement in the game, and the combined mode with the on-screen stick.

Tried in Satisfactory on a Mac: the cursor is back, and with its input set to mouse, keyboard and gamepad together the mouse and the on-screen gamepad both work, also when the gamepad is turned on during the game.
<!-- SECTION:NOTES:END -->
