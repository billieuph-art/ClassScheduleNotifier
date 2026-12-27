#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -f "$tmp/intl"; rmdir "$tmp"' EXIT
swiftc -D IMAGE_TEST -whole-module-optimization -swift-version 5 -o "$tmp/intl" \
 Shared/Core/Language.swift Shared/Core/ScheduleCore.swift iOS/Import/{International,CourseDraft,OCRDocument,OCRCleanup,HeuristicParsers,LayoutParsers,HorizontalGridParser,ScheduleImporter,TextExtractor,PrintedTimetable}.swift \
 iOS/Photos/StudyExtract.swift Tests/{LiveOCRTestSupport,InternationalImages}.swift
"$tmp/intl" "$@"
