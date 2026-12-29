---
id: TASK-5
title: Named pipes fail in apps whose temporary folder has a long path
status: Done
assignee:
  - '@claude'
created_date: '2026-12-29T00:34:00Z'
updated_date: '2026-12-29T01:07:00Z'
labels: []
dependencies: []
priority: high
type: bug
ordinal: 5000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A 64-bit program that makes a named pipe gets "access denied" when the app's temporary folder is too deep. The runtime keeps each pipe as a Unix socket in that folder, and macOS and iOS allow 103 characters for the path of a socket. The path was cut off without a word, so the socket was put somewhere the sandbox does not allow. A long bundle ID is enough on a Mac, and every app folder on an iPhone or iPad is too long already.

Seen in an Unreal Engine 5 game whose crash reporter (Sentry with Crashpad) needs a pipe while the game starts. Direct3D 12 starts, the crash reporter then stops the game's thread, and the window stays black until the engine gives up about a minute later.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 A pipe can be made, opened and closed in a sandboxed app whose temporary folder is longer than 103 characters
- [x] #2 A second process of the same app finds the pipe by its name
- [x] #3 Two pipes with different names never share a socket
- [x] #4 The bundle ID and the place of saves stay as they are, and pipes in short folders keep their name
<!-- AC:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
The name of a pipe's socket is shortened, and reached through the folder's number, only where the full path is longer than macOS allows (w64/pipe_place.h). Short folders keep their names. tests/ios/test_pipe_place64.py has a sandboxed program with a long bundle ID. A game gets the fix with its next build.
<!-- SECTION:FINAL_SUMMARY:END -->
