---
id: TASK-59.1
title: Adjust the number of build workers while a build runs
status: To Do
assignee: []
created_date: '2027-01-01T23:44:00Z'
labels:
  - optimization
dependencies: []
references:
  - tools/build_jobs.py
  - tools/build_ios.py
  - tools/build.py
parent_task_id: TASK-59
priority: high
type: enhancement
ordinal: 55000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The number of workers is chosen once when a step starts, and never changes. Translating counts 8 GB for each worker and uses three quarters of the memory that is free at that moment. A Mac with 18 cores and 128 GB got 6 workers for the 459 modules of Satisfactory for that reason, though many modules are small and memory was freed later. Compiling leaves two cores unused so that the Mac stays usable. Using them might save up to about 10% of the compile step, less when the Mac is busy with something else.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Translating starts another module whenever the free memory and an estimate from the size of the module allow it
- [ ] #2 A build that runs short of memory starts no more work until some is free, and does not fail or make the Mac swap heavily
- [ ] #3 Compiling uses every core at a low priority, and other apps stay responsive
- [ ] #4 A number of workers that the person sets is still respected
- [ ] #5 The log says how many workers ran and what limited them
- [ ] #6 Translating and compiling a large game are timed before and after, and the results are the same files
- [ ] #7 The change applies to 32-bit and 64-bit games and to Mac and iPhone or iPad builds, or the commit says why not
<!-- AC:END -->
