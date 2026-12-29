---
id: TASK-7
title: Threads that share a slim lock wait far too long for it
status: In Progress
assignee:
  - '@claude'
created_date: '2026-12-29T03:29:00Z'
updated_date: '2026-12-29T03:32:00Z'
labels: []
dependencies: []
priority: high
type: bug
ordinal: 7000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A 64-bit program's slim reader/writer locks (SRWLOCK) are locks of the C library, which hand themselves to the next sleeping thread each time. That thread has to wake up first, so every turn costs microseconds while the others stand still. Windows lets a running thread take a free lock.

Seen in a very large factory of an Unreal Engine 5 game: 17 threads update it together, and each spends about 55% of the frame waiting for one such lock. A small program with 12 threads takes 11 to 17 times as long as with a lock that a running thread may take.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Many threads that take turns on one lock take a fraction of the time they took
- [x] #2 Never two writers at once, nor a reader beside a writer, and no thread is left asleep
- [x] #3 A thread that waits gets its turn although others take the lock again and again
- [x] #4 Several threads can read at once, and condition variables work with the lock as before
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
New lock in w64/slim_lock.h, used by w64/k32.c. 12 threads that take turns: 0.16 us a turn instead of 2.7 us. Checks with 16 threads pass with the address, undefined behavior and thread sanitizers, and versions broken on purpose fail them. Not tried in a game yet, so the frame rate of the large factory is still open. 32-bit programs have a lock of their own that never sleeps; it is unchanged.
<!-- SECTION:NOTES:END -->
