---
id: TASK-24
title: Test delayed DLL initialization in 64-bit games
status: Done
assignee:
  - '@codex'
created_date: '2026-12-30T04:29:00Z'
updated_date: '2026-12-30T04:35:00Z'
labels: []
dependencies: []
type: spike
ordinal: 24000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The 64-bit loader starts delay-loaded DLLs before their importers finish startup. Check whether running the translated delay helper restores the expected order and changes the observed startup failure.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 A standalone fixture demonstrates first use of a delay import after startup and checks that importing it does not run its DLL early.
- [x] #2 Keep existing behavior for host providers, absent or invalid providers, ordinary imports and slots without translated helpers.
- [x] #3 Compare Mac startup with the same selected libraries and renderer and record the outcome.
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
Use an opt-in loader comparison for translated guest delay imports. Check the independent loader and translated fixture, then compare launches in a sandboxed app.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
A translated PE32+ probe linked with /delayload entered the program before DLL attach and used the helper once across two successful calls. Checked missing exports, unavailable and host DLLs, untranslatable slots and direct imports. All 40 focused tests and the six SDK probe builds passed.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
Added an opt-in comparison with W64_DELAY_LOAD. The test app now reaches its explicit SDK load with this option enabled. The same initialization failure follows with both timings. Normal launches retain their existing behavior.
<!-- SECTION:FINAL_SUMMARY:END -->
