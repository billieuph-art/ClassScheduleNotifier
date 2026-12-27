#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
swiftc -D IMAGE_TEST -whole-module-optimization -swift-version 5 -o "$tmp/images" \
  Shared/Core/Language.swift Shared/Core/ScheduleCore.swift \
  iOS/Import/{International,CourseDraft,OCRDocument,OCRCleanup,HeuristicParsers,LayoutParsers,HorizontalGridParser,ScheduleImporter,TextExtractor,PrintedTimetable}.swift \
  Tests/{LiveOCRTestSupport,ImageTests}.swift
"$tmp/images"
