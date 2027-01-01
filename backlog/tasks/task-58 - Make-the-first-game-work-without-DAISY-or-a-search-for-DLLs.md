---
id: TASK-58
title: Make the first game work without DAISY or a search for DLLs
status: Done
assignee:
  - '@claude'
created_date: '2027-01-01T15:46:00Z'
updated_date: '2027-01-01T16:17:00Z'
labels: []
dependencies: []
priority: high
type: feature
ordinal: 53000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
People reported that they had to install or build DAISY before Transplant worked. There was no release, and building the app took its Python from DAISY. Microsoft's C++ libraries came from DAISY unless a game had their installer in its folder, and so did Apple's shader converter for DirectX 11 and 12. A game that lacked a library asked the person to find an installer.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 A 32-bit and a 64-bit game build on a Mac without DAISY
- [x] #2 Microsoft's libraries that a game lacks come from Microsoft by themselves, checked against fixed checksums
- [x] #3 Without internet the app says so and a file can still be added by hand
- [x] #4 The checklist names everything else a new Mac lacks, and no message sends people to DAISY
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Little Sprout (32-bit) and a small 64-bit program that needs msvcp140.dll built for the Mac with the tools of a release while the DAISY app could not be read. The second got the library from Microsoft. Every pinned installer was unpacked and has its libraries. bundle.py fetches DAISY 1.3 once, and app/transplant/converter has Apple's library.

Changed since: Apple's library is not in the project. A copy from source gets it with converter/update.py.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
A released app builds 32-bit and 64-bit games without DAISY. Microsoft's C++ and DirectX libraries come from Microsoft during a build, with fixed checksums. The checklist names Rosetta and the iOS platform of Xcode too. Visual C++ 2002 and 2003 have no download, so those files are still added by hand. Full tests: 767 in four parts at once, and ports.sh. Two timing tests of test_perf failed under that load and pass alone.
<!-- SECTION:FINAL_SUMMARY:END -->
