---
id: TASK-57
title: Let the Mac app update itself
status: Done
assignee:
  - '@claude'
created_date: '2027-01-01T15:46:00Z'
updated_date: '2027-01-01T16:12:00Z'
labels: []
dependencies: []
priority: high
type: feature
ordinal: 52000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A new release helps nobody who does not hear of it. The app is not notarized, so an update needs its own proof of where it came from.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 The app finds a newer release now and then and on demand, and the check can be switched off
- [x] #2 The person can install, wait or skip a version, and sees what changed
- [x] #3 A wrong signature, a broken download, a full disk, a folder that cannot be written and a failed replacement leave the old app working
- [x] #4 An update never interrupts a build, the queue, a move of files or a transfer
- [x] #5 Development builds and ones built by hand are never replaced unasked
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Ed25519 with CryptoKit, no framework. The two apps change places with renamex_np, and the old one comes back if the new one does not open. Checked with made-up releases and with the real app: version 5 found version 9, waited for an open window, replaced itself and opened again.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
The app reads a signed update.json of the latest release once a day or when asked, shows what changed in the sidebar and a sheet, and replaces itself after checking signature, checksum, version and that the new app starts. Later, Skip and a switch in Settings > About. Full tests: 767 in four parts at once, and ports.sh. Two timing tests of test_perf failed under that load and pass alone.
<!-- SECTION:FINAL_SUMMARY:END -->
