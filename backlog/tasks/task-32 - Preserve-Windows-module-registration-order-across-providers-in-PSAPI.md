---
id: TASK-32
title: Preserve Windows module registration order across providers in PSAPI
status: Done
assignee:
  - '@codex'
created_date: '2026-12-30T05:47:00Z'
updated_date: '2026-12-30T05:52:00Z'
labels: []
dependencies: []
type: bug
ordinal: 32000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A standalone Windows program sees core system libraries before its dynamically loaded plug-in. Transplant currently enumerates every guest library before the system libraries, even if the plug-in loaded last.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 List the main executable first, then registered libraries in order across providers without changing their membership.
- [x] #2 Check short buffers, late loads and failed process attach with independent tests.
- [x] #3 Run the same Windows program and a Mac Catalyst game before and after the change.
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
Record the relative positions of guest and native modules at registration, read one synchronized snapshot in PSAPI, and check Windows behavior with an independent plug-in.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
The standalone x64 program reported 0 on Windows, 16 before the Mac fix, and 0 afterward. The loader tests verify concurrent enumeration, a missing main image during startup, short buffers, interleaving, and failed DLL initialization. All 53 targeted checks and six SDK builds passed.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
The main executable comes first. Library enumeration preserves the registration order of guest and system libraries across providers. The sandboxed game saw the new ordering and the same module counts. It still stopped during DLL initialization with normal and delayed loading.
<!-- SECTION:FINAL_SUMMARY:END -->
