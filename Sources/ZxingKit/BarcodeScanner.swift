import Foundation
import CoreGraphics
import Synchronization
import ZXingCpp

#if canImport(CoreImage)
import CoreImage
#endif

#if canImport(CoreVideo)
import CoreVideo
#endif

#if canImport(CoreMedia)
import CoreMedia
#endif

/// Dedicated concurrent dispatch queue for CPU-bound C++ barcode processing so synchronous
/// decoding and rendering never starve Swift's cooperative thread pool.
enum ZxingProcessingQueue {
    static let shared = DispatchQueue(
        label: "com.zxingkit.processing",
        qos: .userInitiated,
        attributes: .concurrent
    )

    static func offload<T: Sendable>(
        _ work: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        let isCancelled = Mutex(false)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                shared.async {
                    if isCancelled.withLock({ $0 }) {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    do {
                        continuation.resume(returning: try work())
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            isCancelled.withLock { $0 = true }
        }
    }
}

/// A highly-optimized, thread-safe (`Sendable`) barcode scanner leveraging zxing-cpp.
/// Reuses the underlying C++ decoding reader across scans for maximum throughput.
public struct BarcodeScanner: Sendable {
    /// Private box for non-Sendable CoreGraphics/CoreImage/CoreVideo/CoreMedia read-only handles
    /// when crossing into the dedicated background processing queue on Swift 6.0+.
    private struct ReadOnlyImageBox<Value>: @unchecked Sendable {
        let value: Value
    }

    /// The scanner configuration options.
    public let options: ScannerOptions
    private let reader: ZXIBarcodeReader

    /// Initializes a new `BarcodeScanner` with specified options.
    /// - Parameter options: The ``ScannerOptions`` configuration to apply.
    public init(options: ScannerOptions = ScannerOptions()) {
        self.options = options
        self.reader = Self.createZXIReader(from: options)
    }

    /// Convenience initializer configuring format filtering, tryHarder, and symbol limits.
    /// - Parameters:
    ///   - formats: Set of ``BarcodeFormat`` to filter during decoding (defaults to `[.any]`).
    ///   - tryHarder: Enables deeper analysis for blurry or degraded barcodes.
    ///   - maxNumberOfSymbols: Maximum number of barcodes to detect per image.
    public init(formats: Set<BarcodeFormat> = [.any], tryHarder: Bool = true, maxNumberOfSymbols: Int = 255) {
        var opts = ScannerOptions()
        opts.formats = formats
        opts.tryHarder = tryHarder
        opts.maxNumberOfSymbols = maxNumberOfSymbols
        self.options = opts
        self.reader = Self.createZXIReader(from: opts)
    }

    private static func createZXIReader(from options: ScannerOptions) -> ZXIBarcodeReader {
        let zxiOptions = ZXIReaderOptions()
        zxiOptions.formats = options.formats.map { NSNumber(value: $0.zxiFormat.rawValue) }
        zxiOptions.tryHarder = options.tryHarder
        zxiOptions.tryRotate = options.tryRotate
        zxiOptions.tryInvert = options.tryInvert
        zxiOptions.tryDownscale = options.tryDownscale
        zxiOptions.tryDenoise = options.tryDenoise
        zxiOptions.isPure = options.isPure
        zxiOptions.binarizer = ZXIBinarizer(rawValue: options.binarizer.rawValue) ?? .localAverage
        zxiOptions.downscaleFactor = options.downscaleFactor
        zxiOptions.downscaleThreshold = options.downscaleThreshold
        zxiOptions.minLineCount = options.minLineCount
        zxiOptions.maxNumberOfSymbols = options.maxNumberOfSymbols
        zxiOptions.returnErrors = options.returnErrors
        zxiOptions.eanAddOnSymbol = ZXIEanAddOnSymbol(rawValue: options.eanAddOnSymbol.rawValue) ?? .ignore
        zxiOptions.textMode = ZXITextMode(rawValue: options.textMode.rawValue) ?? .HRI
        zxiOptions.tryCode39ExtendedMode = options.tryCode39ExtendedMode
        zxiOptions.validateCode39CheckSum = options.validateCode39CheckSum
        zxiOptions.validateITFCheckSum = options.validateITFCheckSum
        return ZXIBarcodeReader(options: zxiOptions)
    }

    private func mapResults(_ execute: () throws -> [ZXIResult]) throws -> [BarcodeResult] {
        do {
            return try execute().map { BarcodeResult(from: $0) }
        } catch let error as ZxingError {
            throw error
        } catch {
            throw ZxingError.scanningFailed(error.localizedDescription)
        }
    }

    /// Scans a `CGImage` for barcodes.
    /// - Parameters:
    ///   - cgImage: The `CGImage` to scan.
    ///   - roi: Optional Region of Interest (ROI) bounding box (normalized `0.0...1.0` or pixel coordinates).
    /// - Returns: An array of detected ``BarcodeResult``.
    /// - Throws: ``ZxingError`` if decoding fails.
    public func read(cgImage: CGImage, roi: CGRect? = nil) throws -> [BarcodeResult] {
        try mapResults { try reader.read(cgImage, cropRect: roi ?? .zero) }
    }

    #if canImport(CoreImage)
    /// Scans a `CIImage` for barcodes.
    /// - Parameters:
    ///   - ciImage: The `CIImage` to scan.
    ///   - roi: Optional Region of Interest (ROI) rectangle.
    /// - Returns: An array of detected ``BarcodeResult``.
    /// - Throws: ``ZxingError`` if decoding fails.
    public func read(ciImage: CIImage, roi: CGRect? = nil) throws -> [BarcodeResult] {
        try mapResults { try reader.read(ciImage, cropRect: roi ?? .zero) }
    }
    #endif

    #if canImport(CoreVideo)
    /// Scans a `CVPixelBuffer` for barcodes without unnecessary copy operations.
    /// - Parameters:
    ///   - pixelBuffer: The `CVPixelBuffer` to scan.
    ///   - roi: Optional Region of Interest (ROI) rectangle.
    /// - Returns: An array of detected ``BarcodeResult``.
    /// - Throws: ``ZxingError`` if decoding fails.
    public func read(pixelBuffer: CVPixelBuffer, roi: CGRect? = nil) throws -> [BarcodeResult] {
        try mapResults { try reader.read(pixelBuffer, cropRect: roi ?? .zero) }
    }
    #endif

    #if canImport(CoreMedia)
    /// Scans a `CMSampleBuffer` directly for barcodes.
    /// - Parameters:
    ///   - sampleBuffer: The `CMSampleBuffer` received from AVFoundation.
    ///   - roi: Optional Region of Interest (ROI) rectangle.
    /// - Returns: An array of detected ``BarcodeResult``.
    /// - Throws: ``ZxingError`` if decoding fails.
    public func read(sampleBuffer: CMSampleBuffer, roi: CGRect? = nil) throws -> [BarcodeResult] {
        try mapResults { try reader.read(sampleBuffer, cropRect: roi ?? .zero) }
    }
    #endif

    /// Asynchronously scans a `CGImage` for barcodes on a dedicated background processing queue.
    /// - Parameters:
    ///   - cgImage: The `CGImage` to scan.
    ///   - roi: Optional Region of Interest (ROI) rectangle.
    /// - Returns: An array of detected ``BarcodeResult``.
    /// - Throws: ``ZxingError`` or `CancellationError` if decoding fails or the task is cancelled.
    public func readAsync(cgImage: CGImage, roi: CGRect? = nil) async throws -> [BarcodeResult] {
        let box = ReadOnlyImageBox(value: cgImage)
        return try await ZxingProcessingQueue.offload {
            try self.read(cgImage: box.value, roi: roi)
        }
    }

    #if canImport(CoreImage)
    /// Asynchronously scans a `CIImage` for barcodes on a dedicated background processing queue.
    /// - Parameters:
    ///   - ciImage: The `CIImage` to scan.
    ///   - roi: Optional Region of Interest (ROI) rectangle.
    /// - Returns: An array of detected ``BarcodeResult``.
    /// - Throws: ``ZxingError`` or `CancellationError` if decoding fails or the task is cancelled.
    public func readAsync(ciImage: CIImage, roi: CGRect? = nil) async throws -> [BarcodeResult] {
        let box = ReadOnlyImageBox(value: ciImage)
        return try await ZxingProcessingQueue.offload {
            try self.read(ciImage: box.value, roi: roi)
        }
    }
    #endif

    #if canImport(CoreVideo)
    /// Asynchronously scans a `CVPixelBuffer` for barcodes on a dedicated background processing queue.
    /// - Parameters:
    ///   - pixelBuffer: The `CVPixelBuffer` to scan.
    ///   - roi: Optional Region of Interest (ROI) rectangle.
    /// - Returns: An array of detected ``BarcodeResult``.
    /// - Throws: ``ZxingError`` or `CancellationError` if decoding fails or the task is cancelled.
    public func readAsync(pixelBuffer: CVPixelBuffer, roi: CGRect? = nil) async throws -> [BarcodeResult] {
        let box = ReadOnlyImageBox(value: pixelBuffer)
        return try await ZxingProcessingQueue.offload {
            try self.read(pixelBuffer: box.value, roi: roi)
        }
    }
    #endif

    #if canImport(CoreMedia)
    /// Asynchronously scans a `CMSampleBuffer` for barcodes on a dedicated background processing queue.
    /// - Parameters:
    ///   - sampleBuffer: The `CMSampleBuffer` to scan.
    ///   - roi: Optional Region of Interest (ROI) rectangle.
    /// - Returns: An array of detected ``BarcodeResult``.
    /// - Throws: ``ZxingError`` or `CancellationError` if decoding fails or the task is cancelled.
    public func readAsync(sampleBuffer: CMSampleBuffer, roi: CGRect? = nil) async throws -> [BarcodeResult] {
        let box = ReadOnlyImageBox(value: sampleBuffer)
        return try await ZxingProcessingQueue.offload {
            try self.read(sampleBuffer: box.value, roi: roi)
        }
    }
    #endif
}
