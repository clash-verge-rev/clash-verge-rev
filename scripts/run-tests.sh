#!/bin/bash
# Runs the ClashVergeCore unit tests.
#
# When the active toolchain includes XCTest (Xcode or a full Swift toolchain), this
# simply runs `swift test`. With Command Line Tools only, XCTest is unavailable, so
# the same test files are compiled against a small XCTest-compatible harness in a
# temporary SwiftPM package instead.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if printf 'import XCTest\n' | swiftc -typecheck - >/dev/null 2>&1; then
  exec swift test "$@"
fi

echo "XCTest is not available in this toolchain; using the standalone test harness."
HARNESS="${TMPDIR:-/tmp}/clash-verge-test-harness-$$"
mkdir -p "$HARNESS/Sources/ClashVergeCore" "$HARNESS/Sources/XCTest" "$HARNESS/Tests/ClashVergeCoreTests"
cleanup() {
  if [[ "${KEEP_TEST_HARNESS:-0}" != "1" ]]; then rm -rf "$HARNESS"; fi
}
trap cleanup EXIT

cp "$ROOT"/Sources/ClashVergeCore/*.swift "$HARNESS/Sources/ClashVergeCore/"
cp "$ROOT"/Tests/ClashVergeCoreTests/*.swift "$HARNESS/Tests/ClashVergeCoreTests/"
cp "$ROOT/scripts/test-harness/XCTest.swift" "$HARNESS/Sources/XCTest/XCTest.swift"
python3 "$ROOT/scripts/test-harness/gen_runner.py" "$HARNESS/Tests/ClashVergeCoreTests" "$HARNESS/Tests/ClashVergeCoreTests/RunnerMain.swift"

cat > "$HARNESS/Package.swift" <<'SWIFT'
// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "ClashVergeTestHarness",
    platforms: [.macOS(.v13)],
    targets: [
        .target(
            name: "ClashVergeCore",
            path: "Sources/ClashVergeCore"
        ),
        .target(name: "XCTest", path: "Sources/XCTest"),
        .executableTarget(
            name: "TestHarness",
            dependencies: ["ClashVergeCore", "XCTest"],
            path: "Tests/ClashVergeCoreTests"
        ),
    ],
    swiftLanguageVersions: [.v5]
)
SWIFT

# Build the isolated script host so ConfigRenderer's timeout tests can run against it.
HELPER="$ROOT/.build/debug/ClashVergeScriptRunner"
if [[ ! -x "$HELPER" ]]; then
  (cd "$ROOT" && swift build --product ClashVergeScriptRunner >/dev/null 2>&1) || true
fi
if [[ -x "$HELPER" ]]; then
  export CLASH_VERGE_SCRIPT_RUNNER="$HELPER"
fi

cd "$HARNESS"
swift run TestHarness
