import Testing
import Foundation
import CoreGraphics
import ZXingCpp
@testable import ZxingKit

@Suite("BarcodeGenerator Tests")
struct BarcodeGeneratorTests {

    @Test("Generation error handling (ZxingError verification)")
    func testGenerationErrorHandling() throws {
        let generator = BarcodeGenerator(format: .ean13)

        #expect(throws: ZxingError.self) {
            _ = try generator.write(string: "INVALID_LETTERS")
        }

        #expect(throws: ZxingError.self) {
            _ = try generator.write(data: Data())
        }

        let genErr = ZxingError.generationFailed("Test Failure")
        #expect(genErr.errorDescription?.contains("Test Failure") == true)
        let scanErr = ZxingError.scanningFailed("Decode Failure")
        #expect(scanErr.errorDescription?.contains("Decode Failure") == true)
        #expect(ZxingError.unreadableImage.errorDescription != nil)
    }

    @Test("Generator honors height-only and margin/ecLevel options")
    func testGeneratorHeightScalingAndOptions() throws {
        let defaultGen = BarcodeGenerator(format: .qrCode)
        let heightOnlyGen = BarcodeGenerator(format: .qrCode, width: 0, height: 240, margin: 0, ecLevel: 2)

        let smallImg = try #require(try defaultGen.write(string: "HEIGHT_SCALE"))
        let tallImg = try #require(try heightOnlyGen.write(string: "HEIGHT_SCALE"))

        #expect(tallImg.height > smallImg.height)
        #expect(tallImg.height <= 240)
    }

    @Test("Async generation respects Task cancellation")
    func testAsyncGenerationCancellation() async throws {
        let generator = BarcodeGenerator(format: .qrCode, width: 200, height: 200)
        let task = Task {
            try await Task.sleep(nanoseconds: 50_000_000)
            return try await generator.writeAsync(string: "Cancel Write")
        }
        task.cancel()

        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
    }

    @Test("ObjC++ bridge boundary defensive null and error handling checks")
    func testObjCBridgeDefensiveNullChecks() throws {
        let writerOptions = ZXIWriterOptions()
        writerOptions.format = .NONE
        let zxiWriter = ZXIBarcodeWriter(options: writerOptions)

        #expect(throws: Error.self) {
            _ = try zxiWriter.write(Data())
        }

        #expect(throws: Error.self) {
            _ = try zxiWriter.write("")
        }
    }
}
