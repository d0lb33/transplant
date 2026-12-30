---
id: TASK-13
title: Automatically prepare compressed Windows modules for Transplant builds
status: Done
assignee:
  - '@codex'
created_date: '2026-12-29T23:17:00Z'
updated_date: '2026-12-29T23:32:00Z'
labels: []
dependencies: []
type: enhancement
ordinal: 13000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Supported compressed PE files currently require manual replacement before dependency checks, even when a compatible decoder is available.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Recognize supported UPX and WUS inputs by content and preserve unmodified game files, overrides and ownership requirements.
- [x] #2 Use verified, versioned cached results consistently through scanning, preview, building and rebuilding.
- [x] #3 Exercise failures, invalidation, provider selection and packaging in isolated fixtures.
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
1. Add format-based recognition and a private versioned cache with strict output validation. 2. Prepare only working copies during intake, file-set validation and builds. Keep ownership and provider decisions, zip identity and rebuilds consistent. 3. Test isolated PE fixtures, verify a private sample and build a separate desktop bundle.
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Verified 221 tests across 12 isolated suites. A compressed PE32+ fixture built and rebuilt for Mac Catalyst. A compressed PE32 fixture packaged twice for the iOS library. Both reused the translation, both guest object files and the same ZIP on rebuild. The separate desktop app passed strict signature verification. Swift decoded current and prior preview responses. A private preview with no overrides matched the existing provider plan in module order and content hashes. No game was launched.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
Transplant prepares supported UPX and AMD64 WUS modules in private working copies for desktop intake, provider checks, builds and rebuilds. Cached results are versioned and validated. Original files, provider choices and ownership checks are preserved. Unsupported formats still need compatible inputs. Direct build_ios.py usage expects prepared files.
<!-- SECTION:FINAL_SUMMARY:END -->
