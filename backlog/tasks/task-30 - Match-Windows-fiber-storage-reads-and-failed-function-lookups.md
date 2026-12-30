---
id: TASK-30
title: Match Windows fiber storage reads and failed function lookups
status: Done
assignee:
  - '@codex'
created_date: '2026-12-30T05:14:00Z'
updated_date: '2026-12-30T05:18:00Z'
labels: []
dependencies: []
type: bug
ordinal: 30000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A 64-bit runtime can ask for FlsGetValue2 at startup. Windows provides this read without clearing the thread error. Failed lookups also leave stale errors in Transplant.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 A successful FlsGetValue2 read shares the existing storage and preserves last error, including an empty slot.
- [x] #2 A failed lookup on a valid system module reports ERROR_PROC_NOT_FOUND and success preserves last error.
- [x] #3 Compare a standalone executable on Windows and Mac and check the original app with the same providers.
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
Verify the Win32 behavior with a standalone x64 executable. Test the shared runtime functions and loader with independent fixtures. Rebuild the existing Mac app and check the same startup interval.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
A standalone x64 program returned 4 on Windows, 9 on Mac before the fix and 4 on Mac after the fix. Bit 4 marks API availability. Bits 1 and 8 mark stale lookup errors. The empty slot check also passed. 53 focused tests and six SDK builds passed. The app used the new function and all 12 dynamic lookups in the interval succeeded. Both Mac launches still stopped during DLL initialization.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
FlsGetValue2 shares the existing fiber storage without clearing the caller’s error. A failed named function lookup on a valid module sets ERROR_PROC_NOT_FOUND. This removed the last observed lookup failure during library initialization but did not resolve the startup error.
<!-- SECTION:FINAL_SUMMARY:END -->
