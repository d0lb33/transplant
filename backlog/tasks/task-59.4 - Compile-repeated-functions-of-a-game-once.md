---
id: TASK-59.4
title: Compile repeated functions of a game once
status: To Do
assignee: []
created_date: '2027-01-01T23:44:00Z'
updated_date: '2027-01-01T23:45:00Z'
labels:
  - optimization
dependencies: []
references:
  - tools/guest_parts.py
  - tools/guest_slices.py
  - tools/buildcache.py
  - pe2mac/lift_a64.py
parent_task_id: TASK-59
priority: high
type: enhancement
ordinal: 58000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Many functions of a game are the same except for the addresses in them. Counted over whole games:

| | Lawn Mowing Simulator 2 | Satisfactory |
|---|---|---|
| Functions | 3.2 million | 7.2 million |
| Repeats, by number of functions | 46% | 42% |
| Repeats, by amount of code | 20% | 18% |
| Repeats whose first copy is in the same module, by amount of code | 12% | 3% |

In parts of 10 files of Satisfactory, leaving the repeats out was 21% less work for the compiler (4% to 65% by file). The time to compare functions and to fill in addresses is not measured.

The functions were compared as C without comments, with each address replaced by its place in the order of first use. Two functions with different plain numbers counted as different. About 7,800 repeats were compiled in samples of both games. In nearly all, only names and numbers differed from the first copy. A few had other differences: the compiler builds an address from as many instructions as its value needs, and it also folds an offset into an address. So the text of one copy cannot always be turned into that of another by replacing numbers, and a wrong address could crash a game.

Most repeats of Satisfactory are in another module, so reuse has to work across the game. The same could hold between games that share an engine or library, which has not been checked.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A repeated function is compiled once for the whole game, and its copies are made from that with their own addresses
- [ ] #2 A copy that cannot be proven equal is compiled as before
- [ ] #3 For one 32-bit and two 64-bit games, every reused function is compared with the same function compiled on its own, and none does anything different
- [ ] #4 Fault tables, unwind information and the registers a game sees after a fault or a thread pause are right in reused functions
- [ ] #5 The compile step of Satisfactory takes at least 12% less time with the cost of comparing included, or the change is dropped
- [ ] #6 The number of reused functions is in the log
- [ ] #7 A test covers addresses that need another number of instructions, and offsets folded into addresses
- [ ] #8 The change applies to 32-bit and 64-bit games and to Mac and iPhone or iPad builds, or the commit says why not
<!-- AC:END -->
