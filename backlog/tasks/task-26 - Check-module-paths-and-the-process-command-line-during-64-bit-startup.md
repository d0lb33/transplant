---
id: TASK-26
title: Check module paths and the process command line during 64-bit startup
status: Done
assignee:
  - '@codex'
created_date: '2026-12-30T04:48:00Z'
updated_date: '2026-12-30T04:51:00Z'
labels: []
dependencies: []
type: bug
ordinal: 26000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The 64-bit runtime formats the process command line from a lowercased module name while file name queries use the original path. Full Windows call tracing can rotate before a startup failure and does not identify the filenames returned.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 The program name in the command line preserves the spelling of the executable path reported by the loader.
- [x] #2 Opt-in logging shows module lookup failures, paths and enumeration sizes without recording argument contents or enabling the full call trace.
- [x] #3 Check a mixed-case fixture and compare a Mac launch against its previous result.
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
Use the existing module path helper for command line creation. Add selective logging to the loader and PSAPI path and check the output against a standalone probe.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
A test with a mixed-case PE name failed before the change. It now passes for ANSI and wide command lines and checks that arguments stay out of the trace. All 48 focused checks passed. The Mac test saw two complete enumerations and the same DLL startup error.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
The command line uses the program path from the loader. Optional W64_MODULE_LOG shows the results of module path queries, failed lookups and enumeration sizes. File tracing reports directory creation errors.
<!-- SECTION:FINAL_SUMMARY:END -->
