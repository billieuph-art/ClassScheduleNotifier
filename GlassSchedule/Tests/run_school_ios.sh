#!/bin/bash
# Read images in an iOS simulator and round-trip confirmed previews in an in-memory store.
set -euo pipefail
inputs=$(cd "${1:?folder of PNG images}" && pwd)
mkdir -p "${2:?output folder}"
result=$(cd "$2" && pwd)
shift 2
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
booted=0
cleanup() {
  if [[ "$booted" == 1 ]]; then xcrun simctl shutdown "$udid" || true; fi
  rm -f "$tmp/reader"
  rmdir "$tmp"
}
trap cleanup EXIT
udid=$(xcrun simctl list devices available -j | python3 -c '
import json,sys
devices=json.load(sys.stdin)["devices"]
phones=[d for v in sorted(devices,reverse=True) if ".iOS-26-" in v for d in devices[v] if "iPhone" in d["name"]]
if not phones: raise SystemExit("Install an iOS 26 iPhone simulator runtime in Xcode.")
print(next((d for d in phones if d["state"]=="Booted"),phones[0])["udid"])')
xcrun --sdk iphonesimulator swiftc -target "$(uname -m)-apple-ios26.0-simulator" \
  -D IMAGE_TEST -D SNAPSHOT_TEST -whole-module-optimization -swift-version 5 -o "$tmp/reader" \
  Shared/Core/{Language,ScheduleCore,Color+Hex}.swift iOS/Models/Course.swift iOS/Import/CourseImportStore.swift \
  iOS/Import/{International,CourseDraft,OCRDocument,OCRCleanup,HeuristicParsers,LayoutParsers,HorizontalGridParser,ScheduleImporter,TextExtractor,PrintedTimetable}.swift \
  Tests/LiveOCRTestSupport.swift Tests/SimSchoolImages.swift
if ! xcrun simctl list devices booted | grep -F "$udid"; then
  xcrun simctl boot "$udid"
  booted=1
fi
xcrun simctl spawn "$udid" "$tmp/reader" "$inputs" "$result" "$@" </dev/null
