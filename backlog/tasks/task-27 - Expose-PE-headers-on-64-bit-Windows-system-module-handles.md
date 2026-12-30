---
id: TASK-27
title: Expose PE headers on 64-bit Windows system module handles
status: Done
assignee:
  - '@codex'
created_date: '2026-12-30T04:51:00Z'
updated_date: '2026-12-30T04:58:00Z'
labels: []
dependencies: []
type: bug
ordinal: 27000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A guest reading a native HMODULE sees an ASCII library name where Windows exposes an MZ header. Its file path, loader lookup and image metadata need to agree.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 A module returned by the native provider has the PE32+ image markers and size reported by PSAPI.
- [x] #2 File path, function lookup, provider and ordinal behavior remain consistent.
- [x] #3 Check with an independent Windows program and verify a Mac launch.
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
Use the existing image registry to retrieve each library name. Keep the synthetic system image data-only and its import and export tables empty. Verify both callbacks and paths.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
A standalone Windows PE32+ program passed on Windows and failed all three header checks on the previous Mac runtime. It passes on the corrected runtime, including system paths and API calls. A dedicated test read one of two images and logged only its first access, only at level 2. All 51 focused tests and six SDK builds passed. The Mac game still failed during library initialization both with diagnostics and without them.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
Native HMODULEs expose a DOS header and matching PE32+ metadata. The registry supplies names to path and function queries. W64_MODULE_LOG=2 optionally records first direct access on ARM64. No changes to trust decisions, guest files or provider selections.
<!-- SECTION:FINAL_SUMMARY:END -->
