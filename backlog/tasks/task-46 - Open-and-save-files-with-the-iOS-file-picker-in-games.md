---
id: TASK-46
title: Open and save files with the iOS file picker in games
status: In Progress
assignee: []
created_date: '2026-12-31T16:45:00Z'
updated_date: '2026-12-31T16:58:00Z'
labels: []
dependencies: []
ordinal: 42000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A game that asks the system for a file window gets none on an iPhone or iPad: Mac games and 64-bit Windows games are told that it was cancelled, and 32-bit Windows games have no such calls. The picker of iOS should answer all three, with the file itself and not a copy, so that saving over an opened file works.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 NSOpenPanel and NSSavePanel show the picker and give the chosen files, also to a completion handler
- [ ] #2 GetOpenFileName, GetSaveFileName and the newer file dialogs of 64-bit games do the same
- [x] #3 GetOpenFileName and GetSaveFileName of 32-bit games do the same, and the chosen file can be opened from its path
- [x] #4 The picker shows only the types that the game asks for, and everything when it asks for all
- [x] #5 Cancel is told to the game as cancelled
- [ ] #6 A game opens a file and saves one on an iPhone or iPad
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
One shared picker (runtime/file_panel.h) answers all three kinds of games. Tried in a simulator with iOS 26.5 with a small game of each kind (tests/ios/files_game.sh): open, write back into the opened file, save, keep both, cancel, and the list for LiveContainer. In the iOS 27.2 simulator the Files app itself does not open a folder, so the picker cannot be tried there. An ending that no app declares needs a type of data, or the picker greys its files out. A Mac game that waits for the answer inside a block on the main queue is told that it was cancelled, because the picker needs that queue. Not tried: the newer file dialogs of 64-bit games (IFileOpenDialog), several files at once in the picker, a real device, and the picker on a Mac. Not done: choosing a folder in 32-bit games.
<!-- SECTION:NOTES:END -->
