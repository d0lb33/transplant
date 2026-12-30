---
id: TASK-21
title: Report directory handles as disk files in the 64-bit runtime
status: Done
assignee:
  - '@codex'
created_date: '2026-12-30T03:44:00Z'
updated_date: '2026-12-30T03:49:00Z'
labels: []
dependencies: []
ordinal: 21000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Windows GetFileType reports a disk directory as FILE_TYPE_DISK. The 64-bit implementation reports FILE_TYPE_PIPE and programs then call PeekNamedPipe on their data folders. Some dynamic function lookups during startup also fail without naming the function.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Directory and regular handles return disk, pipe handles return pipe and invalid handles fail with ERROR_INVALID_HANDLE in a standalone test.
- [x] #2 Opt-in diagnostics identify failed native function lookups and the affected Mac build is retested.
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
Run an independent descriptor test before and after the fix. Add failed native lookup names to W64_SOFT, rebuild and compare startup with the same DLLs.
<!-- SECTION:PLAN:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
GetFileType now identifies directories as disk files, rejects invalid handles and preserves the pipe type for sockets and FIFOs. W64_SOFT logs native lookup failures. The directory test failed before the fix and passed afterward, as did 34 focused checks. The rebuilt app still reported its initialization error, so the file type error alone did not cause the stop.
<!-- SECTION:FINAL_SUMMARY:END -->
