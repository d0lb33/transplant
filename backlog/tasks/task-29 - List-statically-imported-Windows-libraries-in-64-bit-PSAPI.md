---
id: TASK-29
title: List statically imported Windows libraries in 64-bit PSAPI
status: Done
assignee:
  - '@codex'
created_date: '2026-12-30T05:04:00Z'
updated_date: '2026-12-30T05:09:00Z'
labels: []
dependencies: []
type: bug
ordinal: 29000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A program can call an imported Windows library before looking up its handle. The module list then omits a provider already in use.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 An independent program sees its statically imported Windows library exactly once before a handle lookup.
- [x] #2 Only resolved direct imports are added. Keep provider choices, guest delays and missing library handling intact.
- [x] #3 Compare a sandboxed Mac startup with the same file set.
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
Compare a small PE program with Windows. Register the native provider when binding a direct import, sharing its identity with later handle queries. Add regression coverage and run both load orders.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
A standalone PE32+ program enumerated its modules before a handle query. The imported shell library appeared once on Windows 11 ARM, was absent on Mac before the fix and appeared once after it. Fixtures also covered a delay import and an unresolved import. 51 focused checks, the extended loader cases and six SDK builds passed.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
Register direct Windows providers with PSAPI using the same stable identity as subsequent handle queries. Both Mac load orders now report the imported libraries. The application still stopped in DLL initialization, including with diagnostics off.
<!-- SECTION:FINAL_SUMMARY:END -->
