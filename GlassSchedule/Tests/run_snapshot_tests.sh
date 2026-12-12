#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
sources=(Shared/Core/ScheduleCore.swift
  iOS/Import/{CourseDraft,OCRDocument,OCRCleanup,HeuristicParsers,LayoutParsers,HorizontalGridParser,ScheduleImporter,TextExtractor}.swift
  Tests/{LiveOCRTestSupport,SnapshotTests}.swift)
fixture="$PWD/Tests/Fixtures/week-cards.png"
flags=(-D IMAGE_TEST -whole-module-optimization -swift-version 5 -o "$tmp/snapshot")
if [[ "${1:-}" == ios ]]; then
  xcrun simctl list devices available
  udid=$(xcrun simctl list devices available -j | python3 -c '
import sys,json
devices=json.load(sys.stdin)["devices"]
phones=[d for v in sorted(devices,reverse=True) if ".iOS-26-" in v for d in devices[v] if "iPhone" in d["name"]]
print(next((d for d in phones if "17 Pro Max" in d["name"]),phones[0])["udid"])')
  xcrun simctl bootstatus "$udid" -b | tail -n 5 &
  boot=$!
  xcrun --sdk iphonesimulator swiftc -target "$(uname -m)-apple-ios26.0-simulator" \
    "${flags[@]}" "${sources[@]}"
  echo "Simulator executable built"; wait "$boot"; echo "Device ready"
  xcrun simctl spawn "$udid" "$tmp/snapshot" "$fixture"
else
  swiftc "${flags[@]}" "${sources[@]}"
  "$tmp/snapshot" "$fixture"
fi
