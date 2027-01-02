---
id: TASK-60
title: Keep what a call left in the flags out of the direction flag in pushf
status: To Do
assignee: []
created_date: '2027-01-02T00:06:00Z'
labels:
  - bug
  - translator
dependencies: []
references:
  - pe2mac/lift_a64.py
  - tests/ios/test_direction_flag.py
priority: low
ordinal: 60000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A call does not bring the flags of its caller, so a function that starts with pushfq stores bits that can be anything, also in the place of the direction flag. If a popfq loads them, every later fill and copy of the thread goes backwards. The same mistake in the state saved for an exception is fixed in w64/a64glue.c (to_ctx). In pe2mac/lift_a64.py, i_pushf and i_pushfd need the same mask: ({EFL} & FL_ARITH) in place of ({EFL}).

It can only matter where a function saves the flags before it sets any. In the games tried, that is in the exception handlers of OpenSSL, which run when an exception passes through its code, and in a few functions that record registers for a crash report. A change to the translator makes every game translate again, so this goes in together with the next change that does that anyway.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 pushf, pushfd and pushfq store the direction flag as the program set it, whatever a call left in the flags
- [ ] #2 A test fails without the change (tests/ios/test_direction_flag.py has the same test for to_ctx)
<!-- AC:END -->
