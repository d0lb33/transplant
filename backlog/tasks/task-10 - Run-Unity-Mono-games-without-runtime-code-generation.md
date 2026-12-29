---
id: TASK-10
title: Run Unity Mono games without runtime code generation
status: In Progress
assignee:
  - '@codex'
created_date: '2026-12-29T04:43:00Z'
labels: []
dependencies: []
ordinal: 10000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Establish an ARM64 baseline using the existing Unity Mono full AOT tools and test the boundaries with native plug-ins.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Verify scripts and native callbacks on a sandboxed Mac without JIT
- [ ] #2 Exercise UI and simulation in a playable scene
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
Test the matching Mono build, generate the bridge, check the target build and iterate from logs. Verify UI scripting separately.
<!-- SECTION:PLAN:END -->
