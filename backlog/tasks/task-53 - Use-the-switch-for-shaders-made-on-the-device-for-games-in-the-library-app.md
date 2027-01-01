---
id: TASK-53
title: Use the switch for shaders made on the device for games in the library app
status: Done
assignee: []
created_date: '2027-01-01T07:24:00Z'
updated_date: '2027-01-01T12:01:00Z'
labels:
  - shaders
dependencies: []
references:
  - app/transplant/PhoneApp.swift
type: bug
ordinal: 48000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Make missing DirectX 12 shaders while playing is a setting of a game, but in the app of many games the translator has to be in the app itself. The Transplant app builds that app without the option, so the switch does nothing there.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 When a game in the library has the switch on, the next build of the library app contains the translator, or the page of the game says what is needed
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
1. The library app gets the translator when a 64-bit game in the Transplant folder has the switch on. 2. An app made before that counts as out of date. 3. The translator takes the older DXBC too, and counters. 4. Tests and docs.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
phone_app puts the translator in when a 64-bit game in the Transplant folder has device_shaders on; an app made without it then counts as out of date. The translator also takes DXBC and buffers with a counter. test_port_setup and test_made12 cover both, and shaders12.sh passes in an iPhone simulator. The iPhone app was built with it once. Not yet tried on a device.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
The next build or update of the library app contains the shader translator as soon as one game has the switch on. Not yet tried on a physical device.
<!-- SECTION:FINAL_SUMMARY:END -->
