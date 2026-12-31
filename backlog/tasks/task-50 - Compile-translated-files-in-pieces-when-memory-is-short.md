---
id: TASK-50
title: Compile translated files in pieces when memory is short
status: Done
assignee:
  - '@claude'
created_date: '2026-12-31T20:04:00Z'
updated_date: '2026-12-31T20:28:00Z'
labels: []
dependencies: []
ordinal: 44000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Compiling one translated file takes up to 2.5 GB, so a Mac with 8 or 16 GB compiles one to three files at once while most of its cores wait. A first build of Satisfactory (2,500 files) then takes most of a day on an M1 MacBook Air. Each function is already compiled without knowledge of the others in its file, so a file can be compiled a part at a time with the same machine code and much less memory.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 A file compiled in slices has every function of one compiled whole, and differs only as after a change of the translator
- [x] #2 The number of compilers follows the smaller memory that a piece takes, up to the cores
- [x] #3 Objects and functions kept by earlier builds stay valid
- [x] #4 The default is chosen from timings of whole files and pieces on a Mac with much memory
- [x] #5 The docs say how it works and how to set it
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
1. Compile the functions of a file in slices and keep them where guest_parts looks. 2. Count on the memory of a slice in build_jobs. 3. Compare time, memory and functions with whole files. 4. Ship the new file with both apps, test, document.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
40 files of Satisfactory, both ways side by side on an M5 Max: same time in all, 2.4% more processor time, highest compiler memory 0.76 GB instead of 2.8 GB. 240 of 136,000 functions differ, nearly all in registers or a few instructions. switch.sh and switch32.sh passed with slices of 3,000 characters, so that every file was cut. Not measured: a full first build, a Mac with little memory, the frame rate of a game. app/build_app.sh did not ship guest_parts.py, which buildcache.py needs, and now does.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
Translated files are compiled a slice at a time by default (tools/guest_slices.py), so a compiler counts for 1 GB instead of 2.5 GB and a Mac with 16 GB runs up to six at once instead of two. On an M5 Max it took the same time and 2.4% more processor time. All 181 test entries passed. Not measured: a full first build on a Mac with little memory, and the frame rate of a game.
<!-- SECTION:FINAL_SUMMARY:END -->
