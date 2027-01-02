---
id: TASK-59.2
title: Test compiling translated code without the first instruction scheduler
status: To Do
assignee: []
created_date: '2027-01-01T23:44:00Z'
labels:
  - optimization
dependencies: []
references:
  - tools/buildcache.py
  - tests/arm64/patterns.py
  - tests/arm64/certify.py
  - docs/ARM64.md
parent_task_id: TASK-59
priority: medium
type: enhancement
ordinal: 56000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The scheduler that clang runs before it assigns registers (-mllvm -enable-misched=false turns it off) is about 12% of the compiler's work in a slice of Satisfactory. Without it the slice had nearly the same number of instructions (67,716 lines against 67,745). Apple's processors reorder instructions themselves, so the code may be as fast without it, but that has not been measured. If it is slower, the option stays off and this is closed with the numbers.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The speed of translated code with and without the scheduler is measured with the patterns in tests/arm64 and in at least one game, on a Mac and on an iPhone or iPad
- [ ] #2 The option is used only if no measurement shows slower code beyond the noise
- [ ] #3 The certifier and the random programs pass with the option
- [ ] #4 Compiled code that is already in the cache is still used after the update
- [ ] #5 The result is written down in docs, also if the option is not used
<!-- AC:END -->
