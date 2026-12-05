import Testing
import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Synchronization
@testable import ZxingKit

@Suite("Camera Streaming Tests")
struct CameraStreamingTests {

    @Test("CameraFrameScanner backpressure frame dropping")
    func testCameraFrameScannerBackpressure() throws {
        let generator = BarcodeGenerator(format: .qrCode, width: 200, height: 200)
        let cgImage = try #require(try generator.write(string: "Backpressure Test"))
        let pixelBuffer = try #require(TestMediaHelpers.makePixelBuffer(from: cgImage))
        let sampleBuffer = try #require(TestMediaHelpers.makeSampleBuffer(from: pixelBuffer))

        let frameScanner = CameraFrameScanner(scanner: BarcodeScanner(formats: [.qrCode]))

        let firstAccepted = frameScanner.processFrame(sampleBuffer) { _ in }
        #expect(firstAccepted == true, "First frame should be accepted")

        let secondAccepted = frameScanner.processFrame(sampleBuffer) { _ in }
        #expect(secondAccepted == false, "Second concurrent frame should be dropped due to backpressure")
    }

    @Test("CameraFrameScanner processFrameAsync scanning")
    func testCameraFrameScannerAsync() async throws {
        let textToEncode = "Async Frame Scanner Test"
        let generator = BarcodeGenerator(format: .qrCode, width: 200, height: 200)
        let cgImage = try #require(try generator.write(string: textToEncode))
        let pixelBuffer = try #require(TestMediaHelpers.makePixelBuffer(from: cgImage))
        let sampleBuffer = try #require(TestMediaHelpers.makeSampleBuffer(from: pixelBuffer))

        let frameScanner = CameraFrameScanner(scanner: BarcodeScanner(formats: [.qrCode]))
        let asyncResults = try await frameScanner.processFrameAsync(sampleBuffer)
        #expect(asyncResults?.first?.text == textToEncode)
    }

    @Test("CameraFrameScanner error handling callback path")
    func testCameraFrameScannerErrorPath() async throws {
        let scanner = BarcodeScanner(formats: [.qrCode])
        let frameScanner = CameraFrameScanner(scanner: scanner)

        var pixelBuffer: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, 0, 0, kCVPixelFormatType_32ARGB, nil, &pixelBuffer)

        if let buffer = pixelBuffer, let sampleBuffer = TestMediaHelpers.makeSampleBuffer(from: buffer) {
            let result: Result<[BarcodeResult], Error> = await withCheckedContinuation { continuation in
                frameScanner.processFrame(sampleBuffer) { res in
                    continuation.resume(returning: res)
                }
            }
            let isError: Bool
            switch result {
            case .failure: isError = true
            case .success: isError = false
            }
            #expect(isError, "Expected failure for zero-sized pixel buffer")
        }
    }

    @Test("BarcodeVideoOutputDelegate AVFoundation synchronous stream integration")
    func testBarcodeVideoOutputDelegate() async throws {
        let textToEncode = "Delegate Stream Test"
        let generator = BarcodeGenerator(format: .qrCode, width: 200, height: 200)
        let cgImage = try #require(try generator.write(string: textToEncode))
        let pixelBuffer = try #require(TestMediaHelpers.makePixelBuffer(from: cgImage))
        let sampleBuffer = try #require(TestMediaHelpers.makeSampleBuffer(from: pixelBuffer))

        let videoDelegate = BarcodeVideoOutputDelegate(
            scanner: BarcodeScanner(formats: [.qrCode]),
            roi: CGRect(x: 0, y: 0, width: 1, height: 1)
        )

        let callbackFlags = Mutex((onResults: false, onError: false))
        videoDelegate.onResults = { results in
            if !results.isEmpty {
                callbackFlags.withLock { $0.onResults = true }
            }
        }
        videoDelegate.onError = { _ in
            callbackFlags.withLock { $0.onError = true }
        }

        let output = AVCaptureVideoDataOutput()
        videoDelegate.captureOutput(
            output,
            didOutput: sampleBuffer,
            from: AVCaptureConnection(inputPorts: [], output: output)
        )

        // Synchronous captureOutput guarantees callback ran before returning
        #expect(callbackFlags.withLock { $0.onResults } == true)

        for await results in videoDelegate.resultsStream {
            #expect(results.count == 1)
            #expect(results.first?.text == textToEncode)
            break
        }
    }

    @Test("BarcodeVideoOutputDelegate Mutex-protected state and concurrent stress test")
    func testDelegateMutexStateAndConcurrentStress() async throws {
        let videoDelegate = BarcodeVideoOutputDelegate()
        #expect(videoDelegate.roi == nil)

        await withTaskGroup(of: Void.self) { group in
            for i in 0..<100 {
                group.addTask {
                    let rect = CGRect(x: Double(i), y: Double(i), width: 100, height: 100)
                    videoDelegate.roi = rect
                    _ = videoDelegate.roi
                    videoDelegate.onResults = { _ in }
                    _ = videoDelegate.onResults
                    videoDelegate.onError = { _ in }
                    _ = videoDelegate.onError
                }
            }
        }

        #expect(videoDelegate.roi != nil)
        #expect(videoDelegate.onResults != nil)
        #expect(videoDelegate.onError != nil)
    }
}
