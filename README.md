<div align="center">

# ZxingKit

**A modern, pure-Swift wrapper for [zxing-cpp](https://github.com/zxing-cpp/zxing-cpp) — scan and generate barcodes with zero friction.**

[![CI](https://github.com/twn39/ZxingKit/actions/workflows/ci.yml/badge.svg)](https://github.com/twn39/ZxingKit/actions/workflows/ci.yml)
[![Swift 6.0+](https://img.shields.io/badge/Swift-6.0%2B-F05138?logo=swift&logoColor=white)](https://swift.org)
[![SPM](https://img.shields.io/badge/SwiftPM-compatible-brightgreen)](https://swift.org/package-manager/)
[![Platform](https://img.shields.io/badge/platforms-iOS%2018%2B%20%7C%20macOS%2015%2B-blue)](https://developer.apple.com)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

</div>

---

ZxingKit bundles **zxing-cpp v3.2.0** and **libzint v2.16.0** directly as Swift Package sources, delivering a fully native SwiftPM experience with **zero external dependencies**, **Privacy Manifest (`PrivacyInfo.xcprivacy`)** included, and **no networking required** at build time.

## ✨ Features

| Capability | Details |
|---|---|
| 📷 **Multi-format scanning** | QR Code, Micro QR, rMQR, DataMatrix, Aztec, PDF417, MicroPDF417, EAN/UPC, Code 128, Code 39, Code 93, ITF, Codabar, DataBar family, MaxiCode, Telepen, DX Film Edge (25+ formats) |
| 🖨️ **Zero-copy generation** | Bundled `libzint` vector renderer with zero-copy `ZXing::Image` → `CGImage` ownership transfer (including MaxiCode, DataBar, rMQR, and more) |
| ⚡ **Real-time camera** | Zero-copy `CVPixelBuffer` (`420YpCbCr8BiPlanar`, `OneComponent8`, `BGRA`, `ARGB`, `RGBA`) & `CMSampleBuffer` paths + `BarcodeVideoOutputDelegate` with `AsyncStream` |
| 🎯 **Fast `CIImage` & Alpha PNG** | Single-pass `kCIFormatL8` ROI rendering on a shared `CIContext`, `CIImage.pixelBuffer` zero-copy fast path, and white alpha compositing for transparent-background PNGs |
| 🔒 **Swift 6 concurrency** | Native `Sendable` types, `Synchronization.Mutex`, dedicated compute queue offloading with `Task` cancellation (never starves Swift's cooperative thread pool) |
| 🧩 **Pure Swift API** | Idiomatic value types (`BarcodeResult: Sendable, Equatable, Codable`), `UIImage`/`NSImage` extensions, and unified `ZxingError` |

## 📐 Architecture

```
┌─────────────────────────────────────────────────────────────┐
│                Your App / SwiftUI / UIKit                   │
└──────────────────────────┬──────────────────────────────────┘
                           │  import ZxingKit
┌──────────────────────────▼──────────────────────────────────┐
│  ZxingKit  (Swift 6 · iOS 18+ / macOS 15+)                  │
│  BarcodeScanner · BarcodeGenerator · BarcodeResult          │
│  ScannerOptions · BarcodeFormat · ZxingError                │
│  BarcodeVideoOutputDelegate · CameraFrameScanner            │
└──────────────────────────┬──────────────────────────────────┘
                           │  ObjC++ bridge (NS_SWIFT_SENDABLE)
┌──────────────────────────▼──────────────────────────────────┐
│  ZXingCpp  (Objective-C++)                                  │
│  ZXIBarcodeReader · ZXIBarcodeWriter                        │
│  ZXIReaderOptions · ZXIWriterOptions · ZXIResult · ZXIFormat│
└───────────────┬─────────────────────────────────────────────┘
                │  C++20 / libzint
┌───────────────▼──────────────┐  ┌──────────────────────────┐
│  ZXingCppCore  (C++20)       │  │  libzint  (C)            │
│  zxing-cpp v3.2.0 + libzueci │  │  zint v2.16.0 (BSD-3)    │
└──────────────────────────────┘  └──────────────────────────┘
```

## 📦 Installation

### Swift Package Manager

Add ZxingKit to your `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/twn39/ZxingKit.git", from: "1.0.0")
],
targets: [
    .target(
        name: "YourTarget",
        dependencies: ["ZxingKit"]
    )
]
```

Or in Xcode: **File → Add Package Dependencies…** and paste the repository URL.

## 🚀 Usage

### Scanning — from `CGImage`

```swift
import ZxingKit

var options = ScannerOptions()
options.formats = [.qrCode, .dataMatrix, .pdf417]
options.tryHarder = true
options.tryRotate = true
options.tryDenoise = false // enable for noisy 2D barcodes (zxing-cpp 3.2+)

let scanner = BarcodeScanner(options: options)

let cgImage: CGImage = /* your image */
let results = try scanner.read(cgImage: cgImage)

for result in results {
    print("Format:   \(result.format)")
    print("Text:     \(result.text)")
    print("Rotation: \(result.rotation)°")
    print("Extra:    \(result.extra)")
    print("Corners:  \(String(describing: result.position))")
}
```

### Scanning — live camera (`AVCaptureVideoDataOutput`)

Follow Apple's recommended AVFoundation pattern by enabling `alwaysDiscardsLateVideoFrames` on a dedicated serial background queue so each `CMSampleBuffer` is returned immediately to the hardware `CVPixelBufferPool`:

```swift
import ZxingKit
import AVFoundation

let scanner = BarcodeScanner(formats: [.qrCode, .ean13], tryHarder: false, maxNumberOfSymbols: 1)
let delegate = BarcodeVideoOutputDelegate(scanner: scanner)

let videoOutput = AVCaptureVideoDataOutput()
videoOutput.alwaysDiscardsLateVideoFrames = true
videoOutput.videoSettings = [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
]
let cameraQueue = DispatchQueue(label: "com.example.camera.barcode", qos: .userInitiated)
videoOutput.setSampleBufferDelegate(delegate, queue: cameraQueue)

// Consume results via Swift Structured Concurrency (buffers newest frame)
Task {
    for await barcodes in delegate.resultsStream {
        print(barcodes.map(\.text))
    }
}
```

### Async scanning (offloaded from the cooperative thread pool)

```swift
import ZxingKit

let scanner = BarcodeScanner()
let ciImage: CIImage = /* your image */

// Runs on a dedicated background processing queue with Task cancellation support
let results = try await scanner.readAsync(ciImage: ciImage)
```

### Generating a barcode

```swift
import ZxingKit

// QR Code
let qrGen = BarcodeGenerator(format: .qrCode, width: 512, height: 512)
if let image: CGImage = try qrGen.write(string: "https://github.com/twn39/ZxingKit") {
    // use image in UIImageView / NSImageView / SwiftUI Image(decorative: image, scale: 1)
}

// MaxiCode (via bundled libzint)
let maxiGen = BarcodeGenerator(format: .maxicode, width: 300, height: 300)
if let image = try maxiGen.write(string: "[)>\u{1E}01\u{1D}9612345\u{1D}001\u{1D}001\u{1D}80012345678") {
    // use image
}

// Async generation
let image = try await qrGen.writeAsync(string: "Hello, ZxingKit!")
```

### Supported `BarcodeFormat` Cases

<details>
<summary>Click to expand full Swift enum list (28 cases)</summary>

**1D Linear Symbologies**

`codabar` · `code39` · `code93` · `code128` · `dataBar` · `dataBarExpanded` · `dataBarStacked` · `dataBarExpandedStacked` · `dataBarLimited` · `dxFilmEdge` · `ean8` · `ean13` · `itf` · `telepen` · `upcA` · `upcE`

**2D Matrix & Stacked Symbologies**

`aztec` · `dataMatrix` · `maxicode` · `pdf417` · `microPdf417` · `qrCode` · `microQrCode` · `rmqrCode`

**Filter Wildcards**

`linearCodes` · `matrixCodes` · `any` · `none`

</details>

## ⚙️ Requirements

| Requirement | Minimum Version |
|---|---|
| Swift | 6.0+ |
| iOS | 18.0+ |
| macOS | 15.0+ |
| Xcode | 16.0+ |

## 🔬 Running Tests & Coverage

```bash
# Run tests (debug and release)
swift test
swift test -c release

# Run SwiftLint
swiftlint lint

# Generate code coverage report (target: 96%+)
./scripts/coverage.sh            # terminal summary
./scripts/coverage.sh --html     # HTML report → .build/codecov/html/index.html
```

CI runs on every push and PR across **Swift 6.0, 6.1, and 6.2** (macOS tests + coverage + Release tests + iOS Simulator UIKit build verification):

| Xcode | Swift | Runner |
|-------|-------|--------|
| 16.0  | 6.0   | macos-15 |
| 16.3  | 6.1   | macos-15 |
| 16.4  | 6.2   | macos-15 |

## 🔄 Upgrading Upstream Sources

To update the bundled `zxing-cpp` or `libzint` to a newer release:

1. **`Sources/ZXingCppCore/` (direct mirror)** — sync upstream `core/src/` into `Sources/ZXingCppCore/` (excluding `libzint/` and `Version.h`).
2. **`Sources/ZXingCppCore/libzint/` (subset sync)** — sync updated files from `zint/backend/` while preserving `stubs.c` (`ZINT_NO_PNG`).
3. **`Sources/ZXingCpp/` (incremental merge — do NOT overwrite)** — diff upstream `wrappers/ios/Sources/Wrapper/` and merge only new options, fields, or enums so ZxingKit's `Sendable`, ROI, `CIContext`, RAII, and `libzint` writer optimizations remain intact.
4. **`Version.h` (both copies)** — update `Sources/ZXingCppCore/Version.h` and `Sources/ZXingCpp/Version.h`, ensuring `ZXING_READERS`, `ZXING_WRITERS`, and `ZXING_ENABLE_UNICODE 1` are defined.
5. **Format parity** — keep `BarcodeFormat` in `Sources/ZxingKit/BarcodeFormat.swift` 1-to-1 synchronized with `ZXIFormat` in `Sources/ZXingCpp/ZXIFormat.h`.
6. **Verify** — run `swift test`, `swift test -c release`, `swiftlint lint`, and `./scripts/coverage.sh`.

### Current Bundled Versions

| Library | Version | Notes |
|---------|---------|-------|
| zxing-cpp | v3.2.0 | `ZXING_ENABLE_UNICODE 1`, `CreateBarcodeFromText/Bytes` + `WriteBarcodeToImage` |
| libzint | v2.16.0 | `ZINT_NO_PNG` — backend vector/bitmap rendering only |

## 📄 License

ZxingKit is released under the **MIT License**. See [LICENSE](LICENSE) for details.

The bundled libraries retain their respective permissive licenses:
- **zxing-cpp**: [Apache-2.0](https://github.com/zxing-cpp/zxing-cpp/blob/master/LICENSE)
- **libzint** (`zint/backend`): [BSD-3-Clause](https://github.com/zint/zint/blob/master/backend/LICENSE)
