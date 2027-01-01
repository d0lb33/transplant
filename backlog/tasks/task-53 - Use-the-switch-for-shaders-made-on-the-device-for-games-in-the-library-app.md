---
id: TASK-53
title: Use the switch for shaders made on the device for games in the library app
status: To Do
assignee: []
created_date: '2027-01-01T07:24:00Z'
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
- [ ] #1 When a game in the library has the switch on, the next build of the library app contains the translator, or the page of the game says what is needed
<!-- AC:END -->
