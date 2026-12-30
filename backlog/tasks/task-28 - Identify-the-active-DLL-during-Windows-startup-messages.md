---
id: TASK-28
title: Identify the active DLL during Windows startup messages
status: Done
assignee:
  - '@codex'
created_date: '2026-12-30T05:00:00Z'
updated_date: '2026-12-30T05:04:00Z'
labels: []
dependencies: []
type: task
ordinal: 28000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A message box or first system image read during startup can come from a worker thread. Distinguish events on the thread running a process attach callback from unrelated activity.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Opt-in module logs distinguish TLS callbacks and DllMain, including nested loads and other threads.
- [x] #2 An image access on ARM64 can be associated with a process attach without locks or allocations in the signal handler.
- [x] #3 Exercise the diagnostics in a fixture and in a Mac launch without changing providers.
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
Use the existing loader serialization to track the current process attach thread. Report the phase on the regular callback path and compare existing thread state for the image diagnostic. Verify diagnostics off and on.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Nested callbacks, worker threads and diagnostics off passed in the loader fixture. In two Mac runs the reported message and the first system image read were on the same process attach thread. All 51 focused checks and six SDK builds passed.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
Module diagnostics now associate startup messages with the active TLS callback or DllMain. The first image access uses preformatted output and compares the existing thread block. The Mac app still stopped during initialization.
<!-- SECTION:FINAL_SUMMARY:END -->
