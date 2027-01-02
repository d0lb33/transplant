---
id: TASK-59.5
title: Work out how a second Mac could share the compiling
status: To Do
assignee: []
created_date: '2027-01-01T23:44:00Z'
labels:
  - optimization
dependencies: []
references:
  - ios/Nearby.m
  - app/transplant/Nearby.swift
  - tools/buildcache.py
parent_task_id: TASK-59
priority: low
type: spike
ordinal: 59000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Each file of translated code is compiled on its own, so a second Mac on the same network could compile some of them. With a Mac of 30 or more cores beside a laptop of 18, the compile step might take about a third of the time. That is a rough guess from the number of cores, without the time to send files. The Transplant app already pairs with other devices and sends games to them. This is a plan only: nothing is built before the person agrees to it.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The plan says how the two Macs find and trust each other, and what is sent between them
- [ ] #2 The plan says what happens when the Macs have different versions of Xcode or Transplant, and when one leaves during a build
- [ ] #3 The time to send the files and results of a large game is measured or estimated from a measured speed
- [ ] #4 The plan compares this with building the whole game on the faster Mac and sending the result
- [ ] #5 The plan ends with a recommendation and the follow-up tasks it needs
<!-- AC:END -->
