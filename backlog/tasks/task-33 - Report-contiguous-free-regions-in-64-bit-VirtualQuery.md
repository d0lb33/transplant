---
id: TASK-33
title: Report contiguous free regions in 64-bit VirtualQuery
status: Done
assignee:
  - '@codex'
created_date: '2026-12-30T08:07:00Z'
updated_date: '2026-12-30T08:12:00Z'
labels: []
dependencies: []
ordinal: 33000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Queries of pages in the same gap currently return a fixed size even when the next mapping is closer or farther away. Verify the result against Windows with a standalone data allocation.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Queries at two offsets within a free gap agree on its end, including when less than 64 KiB remains.
- [x] #2 Bounds and short-buffer handling match the Windows fixture. No changes to allocation or executable memory policy.
- [x] #3 Cover mapped pages and gaps with an independent test on Apple silicon and verify both Apple SDK builds.
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
1. Compare an x64 data-only memory fixture on native Windows and Mac Catalyst. 2. Use the next mapped region and address limit in the shared 64-bit query, keeping mapping and protection decisions unchanged. 3. Retest the fixture, Apple SDKs, and the existing cached startup build.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
The independent x64 PE queried a 576 KiB unmapped range followed by a read-only mapping. Before the change the first and last queries both reported 64 KiB. Windows reported 576 KiB and 4 KiB respectively. Error codes for short buffers and invalid addresses were 24 and 87.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
VirtualQuery now measures free spans to the next mapping or user address limit, releases the Mach object port, and returns Windows errors for invalid sizes and addresses. All 34 recorded fields matched Windows 11 ARM in the Catalyst fixture. All 51 focused tests and six Apple SDK builds passed. This change leaves allocation and execution policy unchanged and covers unmapped gaps only. Host mappings retained by the page pool remain a separate case.
<!-- SECTION:FINAL_SUMMARY:END -->
