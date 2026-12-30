---
id: TASK-25
title: Query loaded 64-bit modules without initializing a DLL
status: Done
assignee:
  - '@codex'
created_date: '2026-12-30T04:39:00Z'
updated_date: '2026-12-30T04:46:00Z'
labels: []
dependencies: []
type: bug
ordinal: 25000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
GetModuleHandle calls LoadLibrary logic for guest modules and the ANSI null-name case returns zero.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Named guest lookups before LoadLibrary return no module and do not call DllMain.
- [x] #2 ANSI, wide and extended lookups agree on loaded guest handles and the main program.
- [x] #3 Verify the Windows behavior with a standalone probe, check provider tests and compare Mac startup.
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
Compare Windows and translated calls in an independent fixture, separate guest lookup from loading, and run a Mac comparison.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
On Windows the test program saw error 126 before LoadLibrary and a valid EXE handle on null lookup. The first translated run failed all five checks. It passed after the fix. A second program showed that Windows exposes distinct handles and paths for three system modules before the first lookup. The translated run now agrees. Both loader modes still reached the same initialization error in the game. All 40 focused tests and six SDK builds passed.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
Guest module queries no longer start DLLs. The main program handle is consistent across A and W calls. The initial PSAPI list includes separate ntdll, kernel32 and kernelbase images. These compatibility fixes did not clear the game startup error.
<!-- SECTION:FINAL_SUMMARY:END -->
