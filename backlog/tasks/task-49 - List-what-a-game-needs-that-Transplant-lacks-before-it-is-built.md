---
id: TASK-49
title: List what a game needs that Transplant lacks before it is built
status: To Do
assignee: []
created_date: '2026-12-31T19:14:00Z'
labels: []
dependencies: []
references:
  - tools/libraries64.py
  - w64/loader.c
  - tools/intake.py
priority: high
type: enhancement
ordinal: 45000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Gaps in the Windows functions are found one crash at a time: a person builds a game for minutes, it closes, and the log names one missing function. A Unity game closed this way because `D3D11On12CreateDevice` was missing, although the name is in its files.

A trial on six 64-bit games took about 3 seconds in total (455 files and 12,905 imports: 1.5 seconds). It read the imports and the function names in the text of each included file and compared them with the table of functions in a finished app. For a game with a known log it found all 4 functions that the log reports missing and `D3D11On12CreateDevice`. It also gave about 39 false alarms, all for imports by number, which the trial did not turn into names as the loader does.

A missing function often does no harm: that game plays without those 4. A plain list would make healthy games look broken, so the result has to say how much each one matters. The check cannot see functions that behave wrongly, speed, memory, most picture problems, or names that a game puts together while it runs.

Start as a command for developers. Showing it on the game page of the Mac app is a later step, once its groups have proven reliable.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A command lists the missing Windows functions of a 64-bit game from its files, without building or running it, and changes nothing in the game folder
- [ ] #2 Imports by number are looked up as the loader does and are not reported when they are provided
- [ ] #3 Functions that a program looks up by name while it runs are included, apart from its own names that only look like Windows functions
- [ ] #4 Each result is in one of three groups with its reason: likely to stop the game, might break a feature, probably harmless
- [ ] #5 For a game that has run, the missing imports are the same as those its log reports
- [ ] #6 One run over several games shows which gaps they share and a total that can be compared over time
- [ ] #7 The largest game tried takes no more than about 5 seconds
- [ ] #8 The output and docs say what the check cannot find, and that an empty result does not mean a game works
- [ ] #9 Tests use small made-up programs for each of these cases
<!-- AC:END -->
