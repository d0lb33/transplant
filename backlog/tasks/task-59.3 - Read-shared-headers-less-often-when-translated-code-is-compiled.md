---
id: TASK-59.3
title: Read shared headers less often when translated code is compiled
status: To Do
assignee: []
created_date: '2027-01-01T23:44:00Z'
labels:
  - optimization
dependencies: []
references:
  - tools/buildcache.py
  - tools/guest_slices.py
parent_task_id: TASK-59
priority: low
type: enhancement
ordinal: 57000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The same headers are read for every slice of a file, and once more when the file is preprocessed for its cache key. A large file has about four slices, so a big game reads them many thousand times. An estimate is 3 to 4% of the compile step. This is the smallest gain of the group and is only worth it if it stays simple.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The compile step of one large game is timed before and after, and is at least 2% shorter, or the change is dropped
- [ ] #2 A changed header, compiler or option still gives a new cache key
- [ ] #3 The objects are the same as before, byte for byte
- [ ] #4 The change applies to 32-bit and 64-bit games and to Mac and iPhone or iPad builds, or the commit says why not
<!-- AC:END -->
