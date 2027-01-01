---
id: TASK-56
title: Publish a release of the Mac app for every push to main
status: In Progress
assignee:
  - '@claude'
created_date: '2027-01-01T15:46:00Z'
updated_date: '2027-01-01T16:17:00Z'
labels: []
dependencies: []
priority: high
type: feature
ordinal: 51000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
People have to build Transplant themselves, and a clean checkout needs DAISY and Apple's converter for that. A release on GitHub lets them download an app that works.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A push to main builds the app and the disk image on a GitHub runner and publishes them with a version that always rises
- [x] #2 A failed build or an older run that ends late publishes nothing
- [x] #3 The release holds nothing of Microsoft's C++ libraries, no game files and nothing private
- [x] #4 The release notes say what changed and how to open the app the first time
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
release.py makes, signs and publishes. Tried on a Mac up to publishing: app, disk image, zip, signed update.json and notes. Publishing was tried with a stand-in for gh (tests/ios/test_updates.py): a newer release that is out already stops it, and a failure removes the draft. Left: the key of the project (app/transplant/release_key.sh) and the first run on GitHub.

Full tests: 767 in four parts at once, and ports.sh. Two timing tests of test_perf failed under that load and pass alone.

Apple's converter library is not in Git. The workflow reads it from a private repository with a read-only key (app/transplant/converter/share.sh), and a release without it stops.
<!-- SECTION:NOTES:END -->
