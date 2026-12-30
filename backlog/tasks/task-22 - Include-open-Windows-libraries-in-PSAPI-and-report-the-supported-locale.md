---
id: TASK-22
title: Include open Windows libraries in PSAPI and report the supported locale
status: Done
assignee:
  - '@codex'
created_date: '2026-12-30T03:49:00Z'
updated_date: '2026-12-30T03:55:00Z'
labels: []
dependencies: []
ordinal: 22000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A program can open system libraries and look up their functions, yet EnumProcessModules omits those handles. The same startup asks for the extended locale APIs that expose the runtime locale.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 PSAPI returns the main image first, reports the full size on short buffers and includes opened runtime libraries exactly once with matching module information.
- [x] #2 Extended locale enumeration and name validation agree with the existing US English locale and support callbacks.
- [x] #3 Check the same Mac file set and record the startup outcome.
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
Add independent registry and locale tests. Expose only existing runtime handles with their actual image size. Implement the two missing Windows 10 locale functions, then rebuild and compare.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
A short buffer test reproduced the omitted handle. The new fixture checks handle identity, count, image size, locale validation and callback parameters. A translated PE32+ app also verified the Windows system path and callback on Mac. All 39 focused checks and both test programs across all three targets passed.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
PSAPI includes opened runtime libraries and their image details. Extended locale calls expose the supported English locale. In the same Mac file set both locale names now resolve. The library still reports an initialization error before the menu. The compatibility changes did not clear that separate blocker.
<!-- SECTION:FINAL_SUMMARY:END -->
