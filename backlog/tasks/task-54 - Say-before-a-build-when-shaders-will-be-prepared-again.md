---
id: TASK-54
title: Say before a build when shaders will be prepared again
status: To Do
assignee: []
created_date: '2027-01-01T07:24:00Z'
labels:
  - shaders
dependencies: []
references:
  - tools/pieces.py
type: enhancement
ordinal: 49000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The forecast of a build looks at the game's code only. After the tools for shaders change, a game still shows as up to date, and a package that is installed keeps its older shaders until somebody builds it again.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The forecast counts shaders that will be prepared, with their time
- [ ] #2 A game whose shaders were prepared by older tools says so on its page
<!-- AC:END -->
