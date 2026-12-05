#if canImport(AVFoundation) && canImport(CoreMedia)
import Foundation
import AVFoundation
import CoreMedia
import CoreGraphics
import Synchronization

/// A high-performance, thread-safe camera frame scanner supporting single-in-flight backpressure frame-dropping.
///
/// Use this when feeding video frames from a shared or non-blocking queue where synchronous decoding
/// is undesirable. For standard `AVCaptureVideoDataOutput` pipelines with `alwaysDiscardsLateVideoFrames = true`
/// on a dedicated serial queue, prefer ``BarcodeVideoOutputDelegate`` for zero buffer-pool retention.
public final class CameraFrameScanner: Sendable {
    private struct SampleBufferBox: @unchecked Sendable {
        let value: CMSampleBuffer
    }

    /// The underlying barcode scanner.
    public let scanner: BarcodeScanner
    private let isProcessing: Mutex<Bool>

    /// Initializes a new `CameraFrameScanner`.
    /// - Parameter scanner: The `BarcodeScanner` instance to use. Defaults to a default scanner.
    public init(scanner: BarcodeScanner = BarcodeScanner()) {
        self.scanner = scanner
        self.isProcessing = Mutex(false)
    }

    /// Process an incoming camera video frame (`CMSampleBuffer`) on the background processing queue.
    /// - Parameters:
    ///   - sampleBuffer: The `CMSampleBuffer` received from `AVCaptureVideoDataOutputSampleBufferDelegate`.
    ///   - roi: Optional Region of Interest (ROI) bounding box (normalized `0.0...1.0` or pixel coordinates).
    ///   - completion: Callback executed when scanning completes.
    /// - Returns: `true` if the frame was accepted for scanning; `false` if dropped due to backpressure.
    @discardableResult
    public func processFrame(
        _ sampleBuffer: CMSampleBuffer,
        roi: CGRect? = nil,
        completion: @escaping @Sendable (Result<[BarcodeResult], Error>) -> Void
    ) -> Bool {
        let acquired = isProcessing.withLock { flag -> Bool in
            guard !flag else { return false }
            flag = true
            return true
        }
        guard acquired else { return false }

        let wrapped = SampleBufferBox(value: sampleBuffer)
        ZxingProcessingQueue.shared.async {
            defer { self.isProcessing.withLock { $0 = false } }
            do {
                let results = try self.scanner.read(sampleBuffer: wrapped.value, roi: roi)
                completion(.success(results))
            } catch {
                completion(.failure(error))
            }
        }
        return true
    }

    /// Process an incoming camera video frame asynchronously.
    /// - Parameters:
    ///   - sampleBuffer: The `CMSampleBuffer` to process.
    ///   - roi: Optional Region of Interest (ROI) rectangle.
    /// - Returns: The array of detected ``BarcodeResult``, or `nil` if the frame was dropped.
    public func processFrameAsync(_ sampleBuffer: CMSampleBuffer, roi: CGRect? = nil) async throws -> [BarcodeResult]? {
        let acquired = isProcessing.withLock { flag -> Bool in
            guard !flag else { return false }
            flag = true
            return true
        }
        guard acquired else { return nil }
        defer { isProcessing.withLock { $0 = false } }

        return try await scanner.readAsync(sampleBuffer: sampleBuffer, roi: roi)
    }
}
#endif
