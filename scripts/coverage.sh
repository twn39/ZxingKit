#!/usr/bin/env bash
set -euo pipefail

# Run tests with code coverage enabled
echo "Running unit tests with code coverage..."
swift test --enable-code-coverage

# Deterministically locate debug bin path, profdata, and test executable
BIN_PATH=$(swift build --show-bin-path)
PROFDATA="$BIN_PATH/codecov/default.profdata"
EXECUTABLE="$BIN_PATH/ZxingKitPackageTests.xctest/Contents/MacOS/ZxingKitPackageTests"

if [ ! -f "$PROFDATA" ]; then
  PROFDATA=$(find "$BIN_PATH" -name "default.profdata" | head -n 1 || true)
fi
if [ ! -f "$EXECUTABLE" ]; then
  EXECUTABLE=$(find "$BIN_PATH" -name "ZxingKitPackageTests" -type f | grep -v "\.dSYM" | head -n 1 || true)
fi

if [ -z "$PROFDATA" ] || [ ! -f "$PROFDATA" ] || [ -z "$EXECUTABLE" ] || [ ! -f "$EXECUTABLE" ]; then
  echo "Error: Could not find profdata or test executable under $BIN_PATH."
  exit 1
fi

echo "========================================================================="
echo "                     ZxingKit Code Coverage Report                       "
echo "========================================================================="
xcrun llvm-cov report "$EXECUTABLE" -instr-profile="$PROFDATA" --ignore-filename-regex="\.build|third_party|Tests"

# Optional: Generate HTML report if --html flag is passed
if [ "${1:-}" == "--html" ]; then
  OUTPUT_DIR=".build/codecov/html"
  xcrun llvm-cov show "$EXECUTABLE" -instr-profile="$PROFDATA" --ignore-filename-regex="\.build|third_party|Tests" -format=html -output-dir="$OUTPUT_DIR"
  echo "HTML coverage report generated at: file://$(pwd)/$OUTPUT_DIR/index.html"
fi
