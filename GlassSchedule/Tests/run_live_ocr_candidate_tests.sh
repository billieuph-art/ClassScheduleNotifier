#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
build_dir="$(mktemp -d)"
trap 'rm -f "$build_dir/ocr-candidate-tests"; rmdir "$build_dir"' EXIT
swiftc -whole-module-optimization -swift-version 5 -o "$build_dir/ocr-candidate-tests" \
  Shared/Core/Language.swift Shared/Core/ScheduleCore.swift iOS/Photos/StudyLabels.swift \
  iOS/Import/{International,CourseDraft,OCRDocument,OCRCleanup,HeuristicParsers,LayoutParsers,HorizontalGridParser,ScheduleImporter}.swift \
  Tests/{LiveOCRTestSupport,LiveOCRCandidateTests}.swift
"$build_dir/ocr-candidate-tests"
