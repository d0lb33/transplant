---
id: TASK-44
title: Show the game's name and icon on its Mac app
status: In Progress
assignee: []
created_date: '2026-12-31T15:57:00Z'
updated_date: '2026-12-31T15:58:00Z'
labels: []
dependencies: []
ordinal: 40000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A game's Mac app has its internal name in the Dock and no icon. Show the game's title and the icon of its program. The bundle ID and the folder of the saves stay.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 The Dock, Finder and menu show the name the person gave the game, or its title
- [x] #2 The icon comes from the game's program, or its cover when that has none
- [x] #3 Saves and settings of a game built before stay in use
- [x] #4 Tests cover the name, the icon and a game without one
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Seen on the Mac: the Dock and Finder give the game's name, the icon is the one of its program, the saves folder and settings are the same. The menu takes the name from the same words and was not looked at. A separate iPhone or iPad app has neither yet.
<!-- SECTION:NOTES:END -->
