import Testing
import CoreGraphics
import CoreImage
import CoreVideo
import CoreMedia
@testable import ZxingKit

#if canImport(AppKit) && !targetEnvironment(macCatalyst)
import AppKit
#endif

@Suite("BarcodeScanner Tests")
struct BarcodeScannerTests {

    @Test("Generate and scan a QR Code")
    func testGenerateAndScanQRCode() throws {
        let textToEncode = "Hello, ZxingKit!"
        let generator = BarcodeGenerator(format: .qrCode, width: 200, height: 200)

        let unwrappedImage = try #require(try generator.write(string: textToEncode), "Failed to generate CGImage")
        #expect(unwrappedImage.width <= 200 && unwrappedImage.width > 100)
        #expect(unwrappedImage.height <= 200 && unwrappedImage.height > 100)

        let scanner = BarcodeScanner(formats: [.qrCode])
        let results = try scanner.read(cgImage: unwrappedImage)

        #expect(results.count == 1)
        let firstResult = try #require(results.first)
        #expect(firstResult.text == textToEncode)
        #expect(firstResult.format == .qrCode)
    }

    @Test("Generate and scan an EAN-13 Barcode")
    func testGenerateAndScanEAN13() throws {
        let ean13Code = "1234567890128"
        let generator = BarcodeGenerator(format: .ean13, width: 300, height: 100)

        let unwrappedImage = try #require(try generator.write(string: ean13Code), "Failed to generate CGImage")
        let scanner = BarcodeScanner(formats: [.ean13])
        let results = try scanner.read(cgImage: unwrappedImage)

        #expect(results.count == 1)
        let firstResult = try #require(results.first)
        #expect(firstResult.text == ean13Code)
        #expect(firstResult.format == .ean13)
        #expect(firstResult.gtin != nil)
    }

    @Test("Test missing barcode scanning")
    func testScanEmptyImage() throws {
        let context = CGContext(
            data: nil,
            width: 100,
            height: 100,
            bitsPerComponent: 8,
            bytesPerRow: 400,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(gray: 1.0, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        let emptyImage = try #require(context.makeImage())

        let scanner = BarcodeScanner()
        let results = try scanner.read(cgImage: emptyImage)
        #expect(results.isEmpty)
    }

    @Test("Generate and scan a MaxiCode using Zint")
    func testGenerateAndScanMaxiCode() throws {
        let textToEncode = "Hello MaxiCode World"
        let generator = BarcodeGenerator(format: .maxicode)

        let unwrappedImage = try #require(try generator.write(string: textToEncode), "Failed to generate MaxiCode")
        let scanner = BarcodeScanner(formats: [.maxicode])
        let results = try scanner.read(cgImage: unwrappedImage)

        #expect(results.count == 1)
        let firstResult = try #require(results.first)
        #expect(firstResult.format == .maxicode)
    }

    @Test("Async scanning processing")
    func testAsyncScanning() async throws {
        let textToEncode = "Async/Await testing"
        let generator = BarcodeGenerator(format: .dataMatrix, width: 150, height: 150)

        let cgImage = try #require(try generator.write(string: textToEncode))
        let scanner = BarcodeScanner(formats: [.dataMatrix])
        let results = try await scanner.readAsync(cgImage: cgImage)

        #expect(results.count == 1)
        #expect(results.first?.text == textToEncode)
        #expect(results.first?.format == .dataMatrix)
    }

    @Test("Async scanning respects Task cancellation and maps scanning errors to ZxingError")
    func testAsyncScanningCancellationAndErrorMapping() async throws {
        let generator = BarcodeGenerator(format: .qrCode, width: 200, height: 200)
        let cgImage = try #require(try generator.write(string: "Cancel Test"))
        let scanner = BarcodeScanner(formats: [.qrCode])

        // 1. Pre-cancelled task hits Task.checkCancellation() inside ZxingProcessingQueue.offload
        let task = Task {
            await Task.yield()
            return try await scanner.readAsync(cgImage: cgImage)
        }
        task.cancel()

        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }

        // 2. Empty CIImage triggers ObjC++ reader failure -> mapped to ZxingError.scanningFailed
        #expect(throws: ZxingError.self) {
            _ = try scanner.read(ciImage: CIImage.empty())
        }
        await #expect(throws: ZxingError.self) {
            _ = try await scanner.readAsync(ciImage: CIImage.empty())
        }
    }

    @Test("Scanner formats filtering")
    func testScannerFormatFiltering() throws {
        let textToEncode = "Test Data"
        let generator = BarcodeGenerator(format: .code128, width: 200, height: 50)
        let cgImage = try #require(try generator.write(string: textToEncode))

        let wrongScanner = BarcodeScanner(formats: [.qrCode, .ean13])
        #expect(try wrongScanner.read(cgImage: cgImage).isEmpty)

        let correctScanner = BarcodeScanner(formats: [.code128])
        let results = try correctScanner.read(cgImage: cgImage)
        #expect(results.count == 1)
        #expect(results.first?.text == textToEncode)
    }

    @Test("Test position and bounding box parsing")
    func testPositionParsing() throws {
        let generator = BarcodeGenerator(format: .qrCode, width: 200, height: 200)
        let cgImage = try #require(try generator.write(string: "PosTest"))

        let scanner = BarcodeScanner(formats: [.qrCode])
        let result = try #require(try scanner.read(cgImage: cgImage).first)
        let position = try #require(result.position)

        let box = position.boundingBox
        #expect(box.width > 50 && box.width <= 200)
        #expect(box.height > 50 && box.height <= 200)
        #expect(box.minX >= 0 && box.maxX <= 200)
        #expect(box.minY >= 0 && box.maxY <= 200)
        #expect(!position.cgPath.isEmpty)
    }

    @Test("Async generation and concurrent CIImage scanning (thread-safe shared CIContext)")
    func testAsyncGeneratorAndConcurrentCIImageScanner() async throws {
        let textToEncode = "CIImage Async test"
        let generator = BarcodeGenerator(format: .qrCode, width: 200, height: 200)
        let cgImage = try #require(try await generator.writeAsync(string: textToEncode))
        let scanner = BarcodeScanner(formats: [.qrCode])

        let decodedTexts = try await withThrowingTaskGroup(of: String?.self, returning: [String?].self) { group in
            for index in 0..<8 {
                let useTransformed = !index.isMultiple(of: 2)
                group.addTask {
                    // Mix direct CGImage-backed CIImages (fast path) and transformed CIImages
                    // (exercising concurrent shared CIContext kCIFormatL8 rendering with non-aligned width).
                    let baseCI = CIImage(cgImage: cgImage)
                    let ciImage = useTransformed
                        ? baseCI.transformed(by: CGAffineTransform(translationX: 1, y: 1))
                        : baseCI
                    let results = try await scanner.readAsync(ciImage: ciImage)
                    return results.first?.text
                }
            }
            var collected: [String?] = []
            for try await text in group {
                collected.append(text)
            }
            return collected
        }

        #expect(decodedTexts.count == 8)
        #expect(
            decodedTexts.allSatisfy { $0 == textToEncode },
            "Expected all concurrent CIImage scans to decode '\(textToEncode)', got: \(decodedTexts)"
        )
    }

    @Test("Binary Data writing and CVPixelBuffer scanning")
    func testDataWritingAndPixelBufferScanning() async throws {
        let rawData = Data("ZxingKit PixelBuffer Test".utf8)
        let generator = BarcodeGenerator(format: .qrCode, width: 200, height: 200)

        let cgImage = try #require(try generator.write(data: rawData))
        let pixelBuffer = try #require(TestMediaHelpers.makePixelBuffer(from: cgImage))
        let scanner = BarcodeScanner(formats: [.qrCode])

        let syncResults = try scanner.read(pixelBuffer: pixelBuffer)
        #expect(syncResults.count == 1)
        #expect(syncResults.first?.text == "ZxingKit PixelBuffer Test")

        let asyncCgImage = try #require(try await generator.writeAsync(data: rawData))
        let asyncBuffer = try #require(TestMediaHelpers.makePixelBuffer(from: asyncCgImage))
        let asyncResults = try await scanner.readAsync(pixelBuffer: asyncBuffer)
        #expect(asyncResults.count == 1)
        #expect(asyncResults.first?.text == "ZxingKit PixelBuffer Test")
    }

    @Test("CMSampleBuffer direct scanning")
    func testCMSampleBufferScanning() throws {
        let textToEncode = "CMSampleBuffer Test"
        let generator = BarcodeGenerator(format: .qrCode, width: 200, height: 200)
        let cgImage = try #require(try generator.write(string: textToEncode))
        let pixelBuffer = try #require(TestMediaHelpers.makePixelBuffer(from: cgImage))
        let sampleBuffer = try #require(TestMediaHelpers.makeSampleBuffer(from: pixelBuffer))

        let scanner = BarcodeScanner(formats: [.qrCode])
        let results = try scanner.read(sampleBuffer: sampleBuffer)
        #expect(results.count == 1)
        #expect(results.first?.text == textToEncode)
    }

    @Test("ROI cropping scanning")
    func testROICroppingScanning() throws {
        let textToEncode = "ROI Test"
        let generator = BarcodeGenerator(format: .qrCode, width: 200, height: 200)
        let cgImage = try #require(try generator.write(string: textToEncode))

        let scanner = BarcodeScanner(formats: [.qrCode])
        let fullResults = try scanner.read(cgImage: cgImage, roi: CGRect(x: 0.0, y: 0.0, width: 1.0, height: 1.0))
        #expect(fullResults.count == 1)

        let missResults = try scanner.read(cgImage: cgImage, roi: CGRect(x: 0.0, y: 0.0, width: 0.1, height: 0.1))
        #expect(missResults.isEmpty)
    }

    @Test("CIImage top-left ROI orientation and pixelBuffer fast path")
    func testCIImageROIOrientationAndPixelBufferFastPath() throws {
        let textToEncode = "CIImage_ROI_TopLeft"
        let generator = BarcodeGenerator(format: .qrCode, width: 160, height: 160)
        let qrImage = try #require(try generator.write(string: textToEncode))

        let canvasSize = 400
        let ctx = try #require(CGContext(
            data: nil,
            width: canvasSize,
            height: canvasSize,
            bitsPerComponent: 8,
            bytesPerRow: canvasSize * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: canvasSize, height: canvasSize))
        ctx.draw(qrImage, in: CGRect(x: 10, y: canvasSize - qrImage.height - 10, width: qrImage.width, height: qrImage.height))
        // Apply a translation so cgImage == nil and extent.origin != .zero, ensuring the
        // CIContext single-pass kCIFormatL8 ROI renderer is exercised rather than the CGImage fast path.
        let canvasCI = CIImage(cgImage: try #require(ctx.makeImage()))
            .transformed(by: CGAffineTransform(translationX: 10, y: 20))
        #expect(canvasCI.cgImage == nil)
        let scanner = BarcodeScanner(formats: [.qrCode])

        let fullResult = try #require(try scanner.read(ciImage: canvasCI).first)
        #expect(fullResult.text == textToEncode)
        let fullBox = try #require(fullResult.position?.boundingBox)
        #expect(fullBox.maxY < 200, "CIImage position must be top-left origin, got maxY=\(fullBox.maxY)")

        let topLeftROI = try scanner.read(ciImage: canvasCI, roi: CGRect(x: 0.0, y: 0.0, width: 0.5, height: 0.5))
        #expect(topLeftROI.first?.text == textToEncode)
        let bottomRightROI = try scanner.read(ciImage: canvasCI, roi: CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5))
        #expect(bottomRightROI.isEmpty)

        let argbBuffer = try #require(TestMediaHelpers.makePixelBuffer(from: qrImage))
        let pbResults = try scanner.read(ciImage: CIImage(cvPixelBuffer: argbBuffer))
        #expect(pbResults.first?.text == textToEncode)
    }

    @Test("OneComponent8 grayscale CVPixelBuffer zero-copy path")
    func testOneComponent8GrayscalePixelBuffer() throws {
        let textToEncode = "OneComponent8_FastPath"
        let generator = BarcodeGenerator(format: .qrCode, width: 160, height: 160)
        let qrImage = try #require(try generator.write(string: textToEncode))

        var grayBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            qrImage.width,
            qrImage.height,
            kCVPixelFormatType_OneComponent8,
            nil,
            &grayBuffer
        )
        #expect(status == kCVReturnSuccess)
        let unwrappedGray = try #require(grayBuffer)
        CVPixelBufferLockBaseAddress(unwrappedGray, [])
        if let base = CVPixelBufferGetBaseAddress(unwrappedGray),
           let grayCtx = CGContext(
               data: base,
               width: qrImage.width,
               height: qrImage.height,
               bitsPerComponent: 8,
               bytesPerRow: CVPixelBufferGetBytesPerRow(unwrappedGray),
               space: CGColorSpaceCreateDeviceGray(),
               bitmapInfo: CGImageAlphaInfo.none.rawValue
           ) {
            grayCtx.draw(qrImage, in: CGRect(x: 0, y: 0, width: qrImage.width, height: qrImage.height))
        }
        CVPixelBufferUnlockBaseAddress(unwrappedGray, [])

        let scanner = BarcodeScanner(formats: [.qrCode])
        let grayResults = try scanner.read(pixelBuffer: unwrappedGray)
        #expect(grayResults.first?.text == textToEncode)
    }

    @Test("Transparent-background PNG CGImage scans accurately via white alpha compositing")
    func testTransparentBackgroundQRCode() throws {
        let textToEncode = "Transparent_Alpha_QR"
        let generator = BarcodeGenerator(format: .qrCode, width: 200, height: 200)
        let opaqueQR = try #require(try generator.write(string: textToEncode))

        // Build an RGBA image where dark modules are opaque black (0,0,0,255)
        // and light background pixels are fully transparent (0,0,0,0).
        let width = opaqueQR.width
        let height = opaqueQR.height
        var grayPixels = [UInt8](repeating: 255, count: width * height)
        let grayCtx = try #require(CGContext(
            data: &grayPixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ))
        grayCtx.draw(opaqueQR, in: CGRect(x: 0, y: 0, width: width, height: height))

        var rgbaPixels = [UInt8](repeating: 0, count: width * height * 4)
        for i in 0..<(width * height) {
            let isDark = grayPixels[i] < 128
            // Dark pixel = (0, 0, 0, 255); transparent white background = (0, 0, 0, 0)
            rgbaPixels[i * 4 + 3] = isDark ? 255 : 0
        }

        let rgbaCtx = try #require(CGContext(
            data: &rgbaPixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let transparentQR = try #require(rgbaCtx.makeImage())

        let scanner = BarcodeScanner(formats: [.qrCode])
        let results = try scanner.read(cgImage: transparentQR)
        #expect(results.first?.text == textToEncode)
    }

    @Test("Concurrency Sendable cross-actor safety verification")
    func testSendableConcurrencySafety() async throws {
        let scanner = BarcodeScanner(formats: [.qrCode])
        let generator = BarcodeGenerator(format: .qrCode, width: 200, height: 200)

        actor ScannerActor {
            let scanner: BarcodeScanner
            init(scanner: BarcodeScanner) { self.scanner = scanner }
            func scan(image: CGImage) throws -> [BarcodeResult] {
                try scanner.read(cgImage: image)
            }
        }

        let cgImage = try #require(try generator.write(string: "Sendable Test"))
        let actorInstance = ScannerActor(scanner: scanner)

        async let task1 = actorInstance.scan(image: cgImage)
        async let task2 = actorInstance.scan(image: cgImage)

        let (res1, res2) = try await (task1, task2)
        #expect(res1.count == 1)
        #expect(res2.count == 1)
    }

    #if canImport(AppKit) && !targetEnvironment(macCatalyst)
    @Test("AppKit NSImage scanning and generation platform extension")
    func testNSImagePlatformExtension() async throws {
        let textToEncode = "NSImage Extension Test"
        let generator = BarcodeGenerator(format: .qrCode, width: 200, height: 200)

        let nsImage = try #require(try generator.writeImage(string: textToEncode))
        let scanner = BarcodeScanner(formats: [.qrCode])

        let results = try scanner.read(image: nsImage)
        #expect(results.count == 1)
        #expect(results.first?.text == textToEncode)

        let asyncNsImage = try #require(try await generator.writeImageAsync(string: textToEncode))
        let asyncResults = try await scanner.readAsync(image: asyncNsImage)
        #expect(asyncResults.count == 1)
        #expect(asyncResults.first?.text == textToEncode)

        let emptyNSImage = AppKit.NSImage(size: NSSize(width: 0, height: 0))
        #expect(throws: ZxingError.self) {
            _ = try scanner.read(image: emptyNSImage)
        }
        await #expect(throws: ZxingError.self) {
            _ = try await scanner.readAsync(image: emptyNSImage)
        }

        let dataImage = try #require(try generator.writeImage(data: Data(textToEncode.utf8)))
        #expect(try scanner.read(image: dataImage).count == 1)

        let asyncDataImage = try #require(try await generator.writeImageAsync(data: Data(textToEncode.utf8)))
        #expect(try await scanner.readAsync(image: asyncDataImage).count == 1)
    }
    #endif
}
