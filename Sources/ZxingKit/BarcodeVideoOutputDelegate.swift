#if canImport(AVFoundation) && canImport(CoreMedia)
import Foundation
import AVFoundation
import CoreGraphics
import CoreMedia
import Synchronization

/// An `AVCaptureVideoDataOutputSampleBufferDelegate` that scans incoming camera frames for barcodes.
///
/// Follows Apple's AVFoundation best practice: configure `AVCaptureVideoDataOutput.alwaysDiscardsLateVideoFrames = true`
/// and attach this delegate on a dedicated serial background `DispatchQueue`. Decoding runs synchronously
/// on that queue so each `CMSampleBuffer` is returned immediately to the hardware `CVPixelBufferPool`
/// with zero cross-thread retention or cooperative thread-pool starvation.
///
/// Results can be consumed either via ``onResults`` or the single-consumer ``resultsStream``.
public final class BarcodeVideoOutputDelegate: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, Sendable {
    /// The underlying barcode scanner.
    public let scanner: BarcodeScanner
    private let state: Mutex<VideoDelegateState>

    /// Optional Region of Interest (ROI) bounding box (normalized `0.0...1.0` or pixel coordinates).
    public var roi: CGRect? {
        get { state.withLock { $0.roi } }
        set { state.withLock { $0.roi = newValue } }
    }

    /// Closure callback invoked when non-empty barcode results are detected.
    public var onResults: (@Sendable ([BarcodeResult]) -> Void)? {
        get { state.withLock { $0.onResults } }
        set { state.withLock { $0.onResults = newValue } }
    }

    /// Closure callback invoked if scanning encounters an error.
    public var onError: (@Sendable (Error) -> Void)? {
        get { state.withLock { $0.onError } }
        set { state.withLock { $0.onError = newValue } }
    }

    /// A single-consumer `AsyncStream` emitting detected barcode results (buffering the newest result).
    public let resultsStream: AsyncStream<[BarcodeResult]>
    private let streamContinuation: AsyncStream<[BarcodeResult]>.Continuation

    /// Initializes a new `BarcodeVideoOutputDelegate`.
    /// - Parameters:
    ///   - scanner: The `BarcodeScanner` instance to use. Defaults to a default scanner.
    ///   - roi: Optional Region of Interest (ROI) rectangle.
    public init(scanner: BarcodeScanner = BarcodeScanner(), roi: CGRect? = nil) {
        self.scanner = scanner
        self.state = Mutex(VideoDelegateState(roi: roi))
        let (stream, continuation) = AsyncStream.makeStream(
            of: [BarcodeResult].self,
            bufferingPolicy: .bufferingNewest(1)
        )
        self.resultsStream = stream
        self.streamContinuation = continuation
        super.init()
    }

    deinit {
        streamContinuation.finish()
    }

    /// Handles incoming camera sample buffers synchronously on AVFoundation's callback queue.
    public func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        let (currentRoi, onResults, onError) = state.withLock { ($0.roi, $0.onResults, $0.onError) }
        do {
            let results = try scanner.read(sampleBuffer: sampleBuffer, roi: currentRoi)
            if !results.isEmpty {
                onResults?(results)
                streamContinuation.yield(results)
            }
        } catch {
            onError?(error)
        }
    }
}

// MARK: - Supporting Types

private struct VideoDelegateState: Sendable {
    var roi: CGRect?
    var onResults: (@Sendable ([BarcodeResult]) -> Void)?
    var onError: (@Sendable (Error) -> Void)?
}
#endif
