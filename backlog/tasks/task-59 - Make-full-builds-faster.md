---
id: TASK-59
title: Make full builds faster
status: To Do
assignee: []
created_date: '2027-01-01T23:44:00Z'
updated_date: '2027-01-02T00:09:00Z'
labels:
  - optimization
dependencies: []
references:
  - tools/buildcache.py
  - tools/build_jobs.py
  - tools/guest_slices.py
  - tools/guest_parts.py
priority: high
type: enhancement
ordinal: 54000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A full build of a large game takes more than an hour on a fast Mac. Satisfactory has 459 modules, 2,926 files to compile and about 12 GB of C. On an M5 Max with 18 cores and 128 GB, translating took about 10 minutes and compiling 56. A full build is needed for every new game, and for most of a game's code after many changes of the translator.

Nearly all of the compile time is clang itself. In one slice of 1.4 MB, about 60% of the compiler's work was machine code generation, 20% the optimizer and 12% reading the C. The cores were full, so the gain has to come from less work, not only from more workers.

These did not help enough and are left out: -O1 (about 5% less time), no loop and SLP vectorizing (about 3%), fast instruction selection and GlobalISel (slightly more work).

The times in the subtasks are estimates from samples. Together they might save a quarter to a third of the compile step of Satisfactory on that Mac. A change of compiler options or of guest_parts.py can make every game compile again, so changes that do that belong in one update.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A full build of one large 64-bit game is timed before and after on the same Mac, and the compile step takes at least 25% less time
- [ ] #2 Games run as fast as before, measured in the same scene
- [ ] #3 Everything still works on the first build, with no step that needs a person to play first
- [ ] #4 The app of a game is no larger than before
<!-- AC:END -->
