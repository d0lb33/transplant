---
id: TASK-48
title: Find plug-ins of Unity IL2CPP games and start Unity on Direct3D 12
status: Done
assignee:
  - '@claude'
created_date: '2026-12-31T19:04:00Z'
updated_date: '2026-12-31T20:07:00Z'
labels: []
dependencies: []
references:
  - tools/libraries64.py
  - w64/d3d12.h
priority: high
type: bug
ordinal: 44000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Transplant reads plug-in names from a Unity game's managed assemblies, which an IL2CPP game does not have, so its sound library and Burst code were left out of the first build. Unity's Direct3D 12 renderer also calls D3D11On12CreateDevice without checking that it exists, so a game closed at once.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 The scan includes plug-ins that an IL2CPP game's GameAssembly.dll or metadata names, and no others
- [x] #2 Mono games get the same libraries as before
- [x] #3 D3D11On12CreateDevice returns the Direct3D 11 device of the same GPU and refuses wrong arguments as Windows does
- [x] #4 A Unity game gets past creating its Direct3D 12 device
- [x] #5 A Mac app converts shaders in the older form (DXBC) while a Direct3D 12 game runs
- [x] #6 A build prepares them from the game files when the game uses Direct3D 12, for the Mac and for iPhone and iPad, and leaves them out otherwise
- [x] #7 Recorded draws of such shaders keep the registers that the game names, also with a geometry shader
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
1. unity_plugins: names in GameAssembly.dll (P/Invoke) and lib_burst_generated in the metadata, only for DLLs in the player's Plugins folders
2. D3D11On12CreateDevice in w64/d3d12.h, on the shared Direct3D 11 device
3. Tests in test_libraries64.py and d3d12_device.m
4. Try both on real games
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
The scan finds the sound library and Burst code of a Unity 6 IL2CPP game; two other Unity games scan as before. D3D11On12CreateDevice is there, and a Unity 2021 game now starts its Direct3D 12 renderer at level 12.1. Its picture stayed black, because its shaders are DXBC and Apple's converter takes only DXIL. Trial by hand: the kit's dxbc2dxil and then conv12 converted all 418 recorded shaders in about 2 seconds, and with them the title screen shows with none missing. The build and the live converter do not do this yet.

The user approved adding the conversion. Unity settings end with the list of graphics interfaces, the first one is what a game starts with. gsmerge.py treated all DXBC as shaders of a Direct3D 11 draw and moved their registers, so recorded Direct3D 12 pairs with a geometry shader could not be made; registers now move only with the Direct3D 11 root signature.

Checked on a Unity 2021 game: with live conversion alone 422 shaders were converted and none missing; with the shaders prepared from its files none had to be converted. Its garden has no grass in Direct3D 12, because the game was built for Direct3D 11 only: all 17 compute shader objects in its files are for that interface, and Unity logs that their kernels are not found. That is a limit of the game, noted in docs/IOS.md, not something to fix here. Not run on an iPhone or iPad with Direct3D 12.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
The scan finds the plug-ins of Unity IL2CPP games, Unity can start on Direct3D 12, and shaders that a Direct3D 12 game gives as DXBC are prepared by the build or converted by the Mac app while the game runs. All tests and the SDK build test pass. Not run on an iPhone or iPad with Direct3D 12. A game built for Direct3D 11 only still lacks its compute shaders there.
<!-- SECTION:FINAL_SUMMARY:END -->
