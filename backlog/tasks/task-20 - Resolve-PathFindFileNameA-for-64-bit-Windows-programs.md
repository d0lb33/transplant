---
id: TASK-20
title: Resolve PathFindFileNameA for 64-bit Windows programs
status: Done
assignee:
  - '@codex'
created_date: '2026-12-30T03:29:00Z'
updated_date: '2026-12-30T03:40:00Z'
labels: []
dependencies: []
ordinal: 20000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A library can call the ANSI shell helper during startup. The missing import returns null and callers expect a pointer into their path.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 A 64-bit guest can resolve the ANSI function by name and receive the filename pointer in the original buffer.
- [x] #2 An independent test covers Windows path separators, drive-relative paths, trailing separators and bare names.
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
Check the crash report, exercise the import through the runtime registry, implement the ANSI equivalent of the wide helper and verify on Mac.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
The lookup fixture failed with no SHLWAPI.dll!PathFindFileNameA before the change. All 27 engine, loader, entry point, file call and file set tests passed after it. The SDK smoke tests built both bitnesses for all three platforms and checked the archives and Mac sandbox. A standalone PE32+ program ran through Mac Catalyst, resolved all four imports, compared the result with its own buffer, printed game.exe from that pointer and exited with code 0.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
Added PathFindFileNameA to the shared 64-bit shell runtime. The ANSI and wide functions share the same separator rules. The original null read cleared in a rebuilt Mac app with the same module hashes. Startup now ends with a separate initialization error before the menu. No call to another missing import was logged.
<!-- SECTION:FINAL_SUMMARY:END -->
