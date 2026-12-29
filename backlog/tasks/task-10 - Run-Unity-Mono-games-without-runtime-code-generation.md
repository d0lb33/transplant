---
id: TASK-10
title: Run Unity Mono games without runtime code generation
status: In Progress
assignee:
  - '@codex'
created_date: '2026-12-29T04:43:00Z'
updated_date: '2026-12-29T15:27:00Z'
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

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Catalyst full AOT now runs managed startup, calls translated plug-ins, and creates a Coherent view with V8 in jitless mode. The signed test app uses the sandbox without a JIT entitlement. The indirect and reflected callback fixture passed. A game content validation failure still prevents the menu and simulation. Leave this task open until an interactive scene is verified.

Mac Catalyst builds now detect the selected 64-bit MonoBleedingEdge player and prepare and cache ARM64 images automatically. The Unity 2022.3 runtime shares Windows paths and special folders with the native shell. Verified signed AOT file access, special folders, callback fixtures, and the packaged import, build and rebuild commands. A sandboxed game reached the error view with jitless V8. Content verification still blocks a playable scene. Keep the task open.
<!-- SECTION:NOTES:END -->
