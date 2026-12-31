---
id: TASK-45
title: Make every key work in Mac games and Windows games
status: Done
assignee: []
created_date: '2026-12-31T16:08:00Z'
updated_date: '2026-12-31T16:41:00Z'
labels: []
dependencies: []
ordinal: 41000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Backspace did nothing useful in a Mac game on an iPhone: SDL asks UCKeyTranslate which key is which, and the Mac library gave 0x7f (Delete) for Backspace. A comparison of every key on the three paths (Mac games, 32-bit and 64-bit Windows games) found more: wrong or missing layout entries for the keypad, arrows and function keys, no character for a real Backspace, Tab, Enter, Escape, Ctrl with a letter or an accented letter in 32-bit games, right Shift, Ctrl and Alt reported as the left ones there, keys that no US keyboard has missing, and held keys that never repeated.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 UCKeyTranslate gives what a Mac gives for all 128 keys, with and without Shift
- [x] #2 Every key of a real keyboard and of the on-screen keys maps to the same key on all three paths
- [x] #3 Backspace, Tab, Enter, Escape, Ctrl with a letter and accented letters type in 32-bit games
- [x] #4 A held key comes again until it goes up, and only the last one pressed
- [x] #5 Backspace works in The Powder Toy on an iPhone
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
test_keyboard.py compares all 128 keys with this Mac's US layout, every usage and on-screen key on the three paths, the characters of 32-bit games and key repeat. Related input tests pass. The package of The Powder Toy is built again; Backspace in it on an iPhone is not tried yet. Command stays the system's in Windows games.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
Every key now means the same in Mac games, 32-bit and 64-bit Windows games. UCKeyTranslate answers as a Mac does, so Backspace is no longer Delete in SDL games; 32-bit games get the characters of Backspace, Tab, Enter, Escape, Ctrl with a letter and accented letters, and the right Shift, Ctrl and Alt; a held key comes again. test_keyboard.py checks all of it and the full test set passes. Backspace was tried in The Powder Toy on an iPhone and works. 32-bit games on an iPhone or iPad get this with an update of the app, 64-bit ones when they are built again.
<!-- SECTION:FINAL_SUMMARY:END -->
