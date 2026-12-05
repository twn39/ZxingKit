import Testing
import CoreGraphics
@testable import ZxingKit

@Suite("Performance Benchmarks", .serialized)
struct PerformanceBenchmarks {

    @Test("Repeated scanning object reuse performance")
    func testScannerObjectReusePerformance() throws {
        let generator = BarcodeGenerator(format: .qrCode, width: 150, height: 150)
        let cgImage = try #require(try generator.write(string: "Object Reuse Performance"))
        let scanner = BarcodeScanner(formats: [.qrCode])

        for _ in 0..<50 {
            let results = try scanner.read(cgImage: cgImage)
            #expect(results.count == 1)
        }
    }

    @Test("Performance Benchmark: Multi-Format Barcode Generation")
    func testPerformanceBarcodeGenerationBenchmark() throws {
        let clock = ContinuousClock()
        let formats: [BarcodeFormat] = [.qrCode, .code128, .ean13, .dataMatrix]

        let duration = try clock.measure {
            for format in formats {
                let generator = BarcodeGenerator(format: format, width: 200, height: 100)
                let text = format == .ean13 ? "1234567890128" : "Benchmark Test 123"
                let image = try generator.write(string: text)
                #expect(image != nil)
            }
        }

        #expect(duration < .seconds(1.0), "4 format generations should execute under 1.0s, actual: \(duration)")
    }

    @Test("Performance Benchmark: High-Resolution 1500x1500 Scanning")
    func testPerformanceHighResolutionScanningBenchmark() throws {
        let generator = BarcodeGenerator(format: .qrCode, width: 1500, height: 1500)
        let cgImage = try #require(try generator.write(string: "HighRes Benchmark"))
        let scanner = BarcodeScanner(formats: [.qrCode], tryHarder: false)

        let clock = ContinuousClock()
        let duration = try clock.measure {
            let results = try scanner.read(cgImage: cgImage)
            #expect(results.count == 1)
        }

        #if DEBUG
        let maxDuration: Duration = .seconds(1.0)
        #else
        let maxDuration: Duration = .milliseconds(200)
        #endif
        #expect(duration < maxDuration, "1500x1500 High-Res scan should complete under \(maxDuration), actual: \(duration)")
    }

    @Test("Performance Benchmark: 100 Frame Video Stream Throughput")
    func testPerformanceVideoStreamThroughputBenchmark() throws {
        let generator = BarcodeGenerator(format: .qrCode, width: 200, height: 200)
        let cgImage = try #require(try generator.write(string: "Stream Benchmark"))
        let pixelBuffer = try #require(TestMediaHelpers.makePixelBuffer(from: cgImage))
        let sampleBuffer = try #require(TestMediaHelpers.makeSampleBuffer(from: pixelBuffer))

        let scanner = BarcodeScanner(formats: [.qrCode])
        let clock = ContinuousClock()
        let frameCount = 100
        let duration = try clock.measure {
            for _ in 0..<frameCount {
                let results = try scanner.read(sampleBuffer: sampleBuffer)
                #expect(results.count == 1)
            }
        }

        let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        let fps = Double(frameCount) / seconds
        #expect(fps > 100.0, "Video frame scanning throughput should exceed 100 fps, actual: \(fps) fps")
    }

    @Test("BarcodeGenerator object reuse performance benchmark")
    func testBarcodeGeneratorObjectReusePerformance() throws {
        let generator = BarcodeGenerator(format: .qrCode, width: 200, height: 200)
        let clock = ContinuousClock()

        let duration = try clock.measure {
            for i in 0..<100 {
                let image = try generator.write(string: "Test string reuse \(i)")
                #expect(image != nil)
            }
        }

        #expect(duration < .seconds(1.0), "100 barcode generations with object reuse should execute under 1.0s, actual: \(duration)")
    }
}
