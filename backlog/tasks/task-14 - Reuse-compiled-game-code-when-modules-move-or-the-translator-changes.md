---
id: TASK-14
title: Reuse compiled game code when modules move or the translator changes
status: In Progress
assignee:
  - '@claude'
created_date: '2026-12-30T00:20:00Z'
updated_date: '2026-12-30T00:33:00Z'
labels: []
dependencies: []
ordinal: 14000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A large game with hundreds of modules compiles all of its code again when a DLL is added, a file set orders the modules differently, or the translator changes a few functions. Satisfactory took 57 minutes for that, although 96% of the code was the same but for its address.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A module keeps its address and number between builds of a game, also when others are added, left out or come in another order, for 32-bit and 64-bit games
- [ ] #2 After a change of the translator only the functions that changed are compiled, and the object is the same as one compiled whole
- [ ] #3 Translated code runs as fast as before, and a first build is not much slower
- [ ] #4 Mac and iPhone or iPad builds use the same places and the same parts
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
1. Keep each module's number and address per game (tools/module_places.py), for 64-bit and 32-bit. 2. Make each translated function independent of the others in its file and cut files at stable places. 3. Keep the assembler text of each function and put a file together from kept and new ones (tools/guest_parts.py). 4. Compare with whole compiles and measure speed of the build and of the translated code.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Satisfactory's 503 DLLs in another order, with one more and with 20 left out: none moves (408 of 417 did before). Slate module, old to new translator: 3,741 of 3,793 functions kept, 27 to 1.9 s of processor time, same object as a first compile; a first compile costs about 3% more. The benchmark of tests/arm64 takes the same cycles: 64-bit -0.3%, 32-bit +0.3%. The first build after this change compiles a game in full, since the translated text changes once.
<!-- SECTION:NOTES:END -->
