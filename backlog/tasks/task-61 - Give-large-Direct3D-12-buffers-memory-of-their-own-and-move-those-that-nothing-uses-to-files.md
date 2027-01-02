---
id: TASK-61
title: >-
  Give large Direct3D 12 buffers memory of their own, and move those that
  nothing uses to files
status: Done
assignee:
  - '@claude'
created_date: '2027-01-02T04:04:00Z'
updated_date: '2027-01-02T14:01:00Z'
labels:
  - optimization
  - memory
dependencies: []
priority: high
ordinal: 61000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
On an iPhone or iPad a large Direct3D 12 game keeps its models in blocks of 32 MB that stay full size when parts of them are free, and models that nothing draws stay in memory. Every Direct3D 12 game should give that memory back.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Memory of a large buffer that goes is free again, whatever lies beside it
- [x] #2 Large buffers that nothing uses move to files when memory is short, and have the same contents when something uses them
- [x] #3 Every way in which a program can name a buffer is counted, and programs whose indirect commands hold addresses keep all of theirs in memory
- [x] #4 No setting or second build is needed, and it works for every Direct3D 12 game
- [x] #5 Measured with a large game at the limits of a phone: memory and frame rate, with and without it
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
1. Check that buffers without memory of their own work for vertices, indices, indirect commands and typed views, and take no longer
2. Give each buffer of 64 KB or more a heap of its own in such a range, where no file is possible
3. Count every way in which a program names one, and move idle ones to files with the code for textures
4. Test each way, destruction, threads and loading, then measure two games with the limits of a phone
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Found while measuring: a texture that a shader only writes through a table was not counted as used. It left after ten seconds while the GPU wrote to it, and Satisfactory lost whole command buffers to GPU address faults under a phone's memory limit. CreateUnorderedAccessView now counts it, and the faults are gone.

Measured on a Mac with an iPhone's limits. Lawn Mowing Simulator 2 at its headquarters: about 2,300 MB instead of 2,450 at the same 124 fps. Satisfactory's menu: no GPU faults any more. Not yet played on a device, nor in a large contract.

Played on an iPhone: the same contract at High took 2,738 MB on average instead of 2,976, with 562 MB free at the tightest instead of 295. No crash and no GPU errors. Not yet played on an iPad, nor through a whole large contract.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
Each Direct3D 12 buffer of 64 KB or more has memory of its own inside a large one, which goes with it, and moves to a file while nothing uses it. Textures that a shader only writes through a table now count as used. Checked with tests, two games with a phone's limits on a Mac, and one on an iPhone. Not checked: an iPad, and a whole large contract. W64_LARGE_BUFFERS=0 turns it off.
<!-- SECTION:FINAL_SUMMARY:END -->
