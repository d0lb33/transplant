---
id: TASK-10
title: Run Unity Mono games without runtime code generation
status: In Progress
assignee:
  - '@codex'
created_date: '2026-12-29T04:43:00Z'
updated_date: '2026-12-29T18:49:00Z'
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

Make the Catalyst Mono bridge independent of native provider choices. Validate conflicts, keep provider and image reuse rules through rebuilds, and test all three Steam choices and P/Invoke in isolation.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Catalyst full AOT now runs managed startup, calls translated plug-ins, and creates a Coherent view with V8 in jitless mode. The signed test app uses the sandbox without a JIT entitlement. The indirect and reflected callback fixture passed. A game content validation failure still prevents the menu and simulation. Leave this task open until an interactive scene is verified.

Mac Catalyst builds now detect the selected 64-bit MonoBleedingEdge player and prepare and cache ARM64 images automatically. The Unity 2022.3 runtime shares Windows paths and special folders with the native shell. Verified signed AOT file access, special folders, callback fixtures, and the packaged import, build and rebuild commands. A sandboxed game reached the error view with jitless V8. Content verification still blocks a playable scene. Keep the task open.

Implemented provider-independent Unity AOT for supported Catalyst players. The native bridge takes Mono requests while the remaining providers follow the active file set. Rebuilds resolve the active set and preserve cache checks. Verified five switches through account, no Steam and game files with fixture providers. The ARM64 loader fixture checks path-qualified P/Invoke targets, direct and delayed imports, forwarding and bridge-free operation. The managed cache reused all unchanged images and invalidated after an assembly edit. In total, 214 selected tests passed. This verifies provider integration only. The playable scene criterion remains open.

Investigating Windows Configuration Manager device queries for native plug-ins selected by a Unity file set. Verify provider discovery, runtime responses and a library build with unchanged translations reused.

Added Windows Configuration Manager root device queries for native plug-ins. All 95 provider, device, loader and cache tests passed. A signed Catalyst file-set build loaded a guest provider through the native Mono bridge and reached the menu. The standard desktop builder resolved an identical plan with all 21 module hashes. Playable scene testing remains open.
<!-- SECTION:NOTES:END -->
