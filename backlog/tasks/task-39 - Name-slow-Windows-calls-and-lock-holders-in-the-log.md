---
id: TASK-39
title: Name slow Windows calls and lock holders in the log
status: Done
assignee: []
created_date: '2026-12-30T22:53:00Z'
updated_date: '2026-12-30T23:02:00Z'
labels: []
dependencies: []
priority: high
type: enhancement
ordinal: 35000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A stutter that comes from the runtime itself showed only as a thread that stands still. The log should name the Windows function that took long, who waited for a lock and who had it, and Direct3D 12 should fill in what each hitch did.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 A Windows call of 5 ms or more is in the log with its name, duration and thread; calls that are meant to wait are left out
- [x] #2 A long wait for a critical section or slim lock names the thread that has it and the function it is in
- [x] #3 Hitches of Direct3D 12 games have draws, passes, uploads and textures
- [x] #4 The report tool names a slow call as the cause of a hitch
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Checked with the probes, the 64-bit dispatcher test, port builds of both formats for both SDKs, and a translated 32-bit and 64-bit game in the app of many games in a simulator, frozen for 40 ms at random. The Direct3D 12 counts were checked with the Direct3D 12 probes. Not measured yet in a large game on a device.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
Every Windows call of a 32-bit or 64-bit game is timed (runtime/slow.h). Those of 5 ms or more, and waits for critical sections and slim locks with their holder, are printed below each hitch and added up every five seconds. 64-bit Direct3D games fill in the hitch line. Threads have the names that 64-bit games give them. tools/perf_report.py names a slow call or a lock as the cause.
<!-- SECTION:FINAL_SUMMARY:END -->
