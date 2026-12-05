# Guidelines for AI Agents

Welcome to **ZxingKit**, a Swift and Objective-C++ wrapper framework for the modern [zxing-cpp](https://github.com/zxing-cpp/zxing-cpp) barcode scanning and generation library (including bundled `libzint` vector barcode rendering).

---

## Project Structure & Architecture

The codebase targets **iOS 18+ / macOS 15+** (Swift 6.0 language mode + C++20) and is organized into three primary SwiftPM targets under `Sources/`:

1. **`ZxingKit` (`Sources/ZxingKit/`)**:
   - Modern, Swift-idiomatic `Sendable` public layer (`BarcodeScanner`, `BarcodeGenerator`, `BarcodeResult`, `Position`, `BarcodeFormat`, `ScannerOptions`, `ZxingError`).
   - Offloads async CPU-bound C++ work to a dedicated concurrent `DispatchQueue` (`ZxingProcessingQueue`) with `Task` cancellation support, and uses Swift 6 `Synchronization.Mutex` for thread-safe camera streaming (`BarcodeVideoOutputDelegate`, `CameraFrameScanner`).

2. **`ZXingCpp` (`Sources/ZXingCpp/`)**:
   - Customized Objective-C++ interop bridge (`ZXIBarcodeReader`, `ZXIBarcodeWriter`, `ZXIReaderOptions`, `ZXIWriterOptions`, `ZXIResult`, `ZXIFormat`).
   - Safely encapsulates C++ RAII lifetimes, `CVPixelBuffer` read locking, single-pass `CIContext` (`kCIFormatL8`) rendering, zero-copy `ZXing::Image` ownership transfer, and `nil` + `NSError**` error bridging.

3. **`ZXingCppCore` (`Sources/ZXingCppCore/`)**:
   - Unmodified upstream C++ core engine synced from `zxing-cpp` (`core/src`).
   - Contains symbology decoders/encoders (`qrcode`, `pdf417`, `datamatrix`, `oned`, `aztec`, `maxicode`), `libzueci` Unicode ECI transcoding, and embedded `libzint` for vector barcode rendering.

---

## Build & Verification Commands

When making changes to this codebase, always verify compilation, lint, and test execution:

```bash
# Build the package
swift build

# Run unit and integration tests (debug and release)
swift test
swift test -c release

# Run SwiftLint (0 violations expected)
swiftlint lint

# Run tests and generate code coverage report (96%+ coverage target)
./scripts/coverage.sh         # Terminal summary
./scripts/coverage.sh --html  # Generate HTML report at .build/codecov/html/index.html

# Rebuild codebase knowledge graph (automatically loads .codegraphrc)
codegraph build .
```

---

## Upstream Synchronization Guidelines (`zxing-cpp`)

When upgrading the bundled `zxing-cpp` engine and `libzint`:

1. **`Sources/ZXingCppCore/` (Direct Mirror Sync)**:
   - Keep `Sources/ZXingCppCore/` free of ZxingKit-specific source edits so it can be cleanly mirrored from upstream `core/src/` (e.g. `rsync -a --delete --exclude='libzint' --exclude='Version.h' <upstream>/core/src/ Sources/ZXingCppCore/`).
2. **`Sources/ZXingCppCore/libzint/` (Subset Sync — Preserve `stubs.c`)**:
   - Sync updated backend files from upstream `zint/backend/` into `Sources/ZXingCppCore/libzint/`, and **preserve `stubs.c`** (required for `ZINT_NO_PNG`).
3. **`Sources/ZXingCpp/` (Incremental Merge — DO NOT Overwrite)**:
   - **Never overwrite `Sources/ZXingCpp/` directly** from upstream `wrappers/ios/Sources/Wrapper/`. This layer contains ZxingKit-specific features and optimizations: `NS_SWIFT_SENDABLE`, `readonly` snapshotted options, process-wide `dispatch_once` `CIContext` & `kCGColorSpaceGenericGrayGamma2_2`, single-pass `kCIFormatL8` ROI rendering, `CIImage.pixelBuffer` & `OneComponent8`/YUV/BGRA/ARGB/RGBA zero-copy RAII paths, white alpha compositing for transparent PNGs, `nil`-return `NSError**` bridging, `hasValidPosition`, nullable `gtin`, zero-copy `libzint` `ZXIBarcodeWriter`, `ZXIFormatHelper` sub-variant mappings, and `module.modulemap` header excludes.
   - Instead, diff upstream `wrappers/ios/Sources/Wrapper/` between the previous and target tags and merge only new options, metadata fields, or format enums incrementally.
4. **`Version.h` (Keep Both Copies in Sync)**:
   - Ensure `Sources/ZXingCppCore/Version.h` and `Sources/ZXingCpp/Version.h` both define `ZXING_READERS`, `ZXING_WRITERS`, **`ZXING_ENABLE_UNICODE 1`** (required by `libzueci` in `zxing-cpp` 3.2+), and the updated `ZXING_VERSION_*` macros.
5. **Enum Parity**:
   - Keep `BarcodeFormat` raw values in `Sources/ZxingKit/BarcodeFormat.swift` 1-to-1 synchronized with `ZXIFormat` in `Sources/ZXingCpp/ZXIFormat.h` (enforced by `testBarcodeFormat1To1Mapping`).

---

## codegraph-gen

This project maintains a codebase knowledge graph at `.codegraph/`.

### Guidelines for AI Agents (Antigravity, Claude Code, Cursor, Roo Code, etc.)

You MUST follow these rules when working in this codebase:

1. **Prioritize the Knowledge Graph**:
   - Before answering architecture, design, or codebase structure questions, you **MUST** read [.codegraph/README.md](.codegraph/README.md) to understand the system overview, god nodes, and logical community structure.
   - Use [.codegraph/components/](.codegraph/components/) and [.codegraph/nodes/](.codegraph/nodes/) to navigate component boundaries, file relationships, and symbol definitions. This is much faster and more token-efficient than reading raw source files directly.

2. **AI Architectural Insights**:
   - Check [.codegraph/README.md](.codegraph/README.md) for a section titled `AI Architectural Insights`.
   - If this section is missing, incomplete, or contains placeholders, read [.codegraph/AGENT_PROMPT.md](.codegraph/AGENT_PROMPT.md), perform a deep architectural analysis of the project, and write your report into that section. Do not overwrite other sections.

3. **Keep Graph Sync'd**:
   - Whenever you create, delete, or modify code files, you **SHOULD** remind the user to run `codegraph build .` to rebuild the knowledge graph and keep it current.
   - When running the build command, exclude irrelevant or generated directories (e.g., third-party dependencies, build folders, or documentation) using the `-e`/`--exclude` flag to keep the graph focused and clean (e.g., `codegraph build . -e third_party/`).
