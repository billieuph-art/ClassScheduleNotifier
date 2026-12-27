#!/bin/bash
set -euo pipefail
inputs=$(cd "$1" && pwd)
mkdir -p "$2"
result=$(cd "$2" && pwd)
shift 2
cd "$(dirname "$0")/.."
binary=$(mktemp -d)
trap 'rm -f "$binary/replay"; rmdir "$binary"' EXIT
swiftc -D IMAGE_TEST -whole-module-optimization -swift-version 5 -o "$binary/replay" \
 Shared/Core/{Language,ScheduleCore}.swift \
 iOS/Import/{International,CourseDraft,OCRDocument,OCRCleanup,HeuristicParsers,LayoutParsers,HorizontalGridParser,ScheduleImporter,TextExtractor,PrintedTimetable}.swift \
 Tests/{LiveOCRTestSupport,ReplayTimetables}.swift
"$binary/replay" "$inputs" "$result" "$@"
