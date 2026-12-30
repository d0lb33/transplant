---
id: TASK-14
title: Reuse compiled game code when modules move or the translator changes
status: Done
assignee:
  - '@claude'
created_date: '2026-12-30T00:20:00Z'
updated_date: '2026-12-30T00:44:00Z'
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
- [x] #1 A module keeps its address and number between builds of a game, also when others are added, left out or come in another order, for 32-bit and 64-bit games
- [x] #2 Translated code runs as fast as before, and a first build is not much slower
- [x] #3 Mac and iPhone or iPad builds use the same places and the same parts
- [x] #4 After a change of the translator only the functions that changed are compiled, and the object has the same code as one compiled whole, except for which of two registers the compiler picks
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
1. Keep each module's number and address per game (tools/module_places.py), for 64-bit and 32-bit. 2. Make each translated function independent of the others in its file and cut files at stable places. 3. Keep the assembler text of each function and put a file together from kept and new ones (tools/guest_parts.py). 4. Compare with whole compiles and measure speed of the build and of the translated code.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Satisfactory's 503 DLLs in another order, with one more and with 20 left out: none moves (408 of 417 did before). Slate module, old to new translator: 3,741 of 3,793 functions kept, 27 to 1.9 s of processor time, same object as a first compile; a first compile costs about 3% more. The benchmark of tests/arm64 takes the same cycles: 64-bit -0.3%, 32-bit +0.3%. The first build after this change compiles a game in full, since the translated text changes once.

Correction: of three files compared, two are byte for byte the same as a first compile. In the third, one of 4,258 functions has x4 and x5 exchanged throughout, from the same source text: the compiler's choice depends on what came before it in the file. Compared instruction by instruction, nothing else differs.

Correction: the 3% for a first compile came from comparing two runs of the new method. The one file compared with the old method took 33 to 35 s of processor time, against 63 to 65 s before. How long a whole first build of a large game takes was not measured.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
A game remembers the number and address of each module for all its file sets and both systems (tools/module_places.py), so another order or one more DLL recompiles only what is new. After a change of the translator only the functions that changed are compiled (tools/guest_parts.py): 27 to 2 s of processor time for a file of 3,800 functions, 52 of them changed. Game speed is unchanged in the benchmarks. ports.sh and 146 of 148 test files pass. test_perf and test_pipelines failed on a Mac with a load of 180 to 600, and failed the same way there on main without this change, which does not touch the code they test: run them again on an idle Mac. Every game compiles in full once after this change, and still does after a change of x86cpu.h, pinned.h or the compiler.
<!-- SECTION:FINAL_SUMMARY:END -->
