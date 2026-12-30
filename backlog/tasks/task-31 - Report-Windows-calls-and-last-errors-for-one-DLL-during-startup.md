---
id: TASK-31
title: Report Windows calls and last errors for one DLL during startup
status: Done
assignee:
  - '@codex'
created_date: '2026-12-30T05:37:00Z'
updated_date: '2026-12-30T05:45:00Z'
labels: []
dependencies: []
type: enhancement
ordinal: 31000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Full call tracing rotates logs and mixes background threads with loader activity. Let a developer select one library and inspect the calls completed on its attach thread.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 The diagnostic is opt-in and excludes background threads and nested DLLs.
- [x] #2 A startup message or callback return gives a bounded summary of Windows calls including last error changes. No guest buffers are read for logging.
- [x] #3 Verify the filter with a standalone fixture and check a sandboxed Mac launch.
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
Filter the ARM64 Windows dispatcher trace by the current loader callback. Keep per-API counts and recent calls, test nested loading and report a private startup run.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
The fixture covers case-insensitive selection, nested callbacks, other threads, bounded output, last errors and path capacities. Verified 53 targeted tests, six SDK smoke builds and two sandboxed Mac startup traces.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
W64_ATTACH_LOG selects one DLL for process attach diagnostics. The loader reports file flags, Windows error transitions, per-function counts and recent calls at a message box or return. The same startup failure reproduced in two configurations with no full module path buffers. The trace does not establish the reason for the dialog.
<!-- SECTION:FINAL_SUMMARY:END -->
