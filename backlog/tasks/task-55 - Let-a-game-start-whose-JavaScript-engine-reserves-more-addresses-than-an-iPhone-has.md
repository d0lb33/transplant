---
id: TASK-55
title: >-
  Let a game start whose JavaScript engine reserves more addresses than an
  iPhone has
status: To Do
assignee: []
created_date: '2027-01-01T09:55:00Z'
labels: []
dependencies:
  - TASK-51
references:
  - w64/k32.c
  - w64/vm_free.h
priority: high
type: bug
ordinal: 50000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Cities: Skylines II ends after 7 to 14 seconds on a Mac with an iPhone's addresses (W64_PHONE=1), in Direct3D 11 and 12. Its interface runs on V8, which reserves 8192 MB at once. The log says 'no addresses left for 8192 MB'. Without W64_PHONE it runs.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The game reaches its menu with W64_PHONE=1
- [ ] #2 The fix depends on the size and use of the reservation, not on the game
<!-- AC:END -->
