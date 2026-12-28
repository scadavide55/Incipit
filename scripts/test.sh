#!/bin/bash
# Builds and runs the tests. Build output goes to Xcode's default DerivedData.
set -euo pipefail
cd "$(dirname "$0")/.."
xcodegen generate --quiet
xcodebuild -project Incipit.xcodeproj -scheme Incipit -configuration Debug \
  -destination 'platform=macOS,arch=arm64' test "$@" 2>&1 |
  grep -E "error:|warning: .*/Incipit|with [1-9][0-9]* failures|Executed|GENERATED|\*\* |XCTAssert|failed \(" |
  grep -v "Connection" | sort -u
