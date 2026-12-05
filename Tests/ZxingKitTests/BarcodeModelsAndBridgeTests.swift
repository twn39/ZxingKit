import Testing
import Foundation
import ZXingCpp
@testable import ZxingKit

@Suite("Barcode Models & Bridge Tests")
struct BarcodeModelsAndBridgeTests {

    @Test("1-to-1 BarcodeFormat raw value mapping verification")
    func testBarcodeFormat1To1Mapping() throws {
        #expect(BarcodeFormat.allCases.count == 28)

        for format in BarcodeFormat.allCases {
            let zxiFormat = format.zxiFormat
            #expect(zxiFormat.rawValue == format.rawValue)

            let reverseFormat = BarcodeFormat(zxiFormat: zxiFormat)
            #expect(reverseFormat == format)
        }
    }

    @Test("Defensive handling for invalid enum raw values")
    func testDefensiveEnumMapping() throws {
        let invalidZXIFormat = ZXIFormat(rawValue: 9999) ?? .NONE
        let fallbackFormat = BarcodeFormat(zxiFormat: invalidZXIFormat)
        #expect(fallbackFormat == .none)
    }

    @Test("ScannerOptions all properties and custom binarizer / textMode / eanAddOn")
    func testScannerOptionsVariations() throws {
        var options = ScannerOptions()
        options.formats = [.qrCode, .code128]
        options.tryHarder = true
        options.tryRotate = true
        options.tryInvert = true
        options.tryDownscale = true
        options.tryDenoise = true
        options.isPure = true
        options.binarizer = .globalHistogram
        options.downscaleFactor = 2
        options.downscaleThreshold = 400
        options.minLineCount = 3
        options.maxNumberOfSymbols = 10
        options.returnErrors = true
        options.eanAddOnSymbol = .require
        options.textMode = .plain
        options.tryCode39ExtendedMode = true
        options.validateCode39CheckSum = true
        options.validateITFCheckSum = true

        let scanner = BarcodeScanner(options: options)
        #expect(scanner.options.binarizer == .globalHistogram)
        #expect(scanner.options.textMode == .plain)
        #expect(scanner.options.eanAddOnSymbol == .require)
        #expect(scanner.options.tryCode39ExtendedMode == true)
        #expect(scanner.options.validateCode39CheckSum == true)
        #expect(scanner.options.validateITFCheckSum == true)

        let generator = BarcodeGenerator(format: .qrCode, width: 200, height: 200)
        let cgImage = try #require(try generator.write(string: "Options Test"))
        let results = try scanner.read(cgImage: cgImage)
        #expect(results.count == 1)

        #expect(Binarizer.allCases.count == 4)
        #expect(EanAddOnSymbol.allCases.count == 3)
        #expect(TextMode.allCases.count == 6)
    }

    @Test("BarcodeScanner convenience init and ScannerOptions share same tryHarder default")
    func testTryHarderDefaultConsistency() {
        let fromConvenience = BarcodeScanner()
        let fromOptions = BarcodeScanner(options: ScannerOptions())
        #expect(fromConvenience.options.tryHarder == fromOptions.options.tryHarder)

        var opts = ScannerOptions()
        opts.maxNumberOfSymbols = 5
        let multiScanner = BarcodeScanner(options: opts)
        #expect(multiScanner.options.maxNumberOfSymbols == 5)
    }

    @Test("BarcodeResult Equatable, Codable, nil GTIN, and zxing-cpp 3.2.0 metadata")
    func testBarcodeResultFeaturesAndZXingCpp320() throws {
        let generator = BarcodeGenerator(format: .qrCode, width: 250, height: 250)
        let image = try #require(try generator.write(string: "ZXING_3_2_0_中文测试"))

        var opts = ScannerOptions()
        opts.formats = [.qrCode]
        opts.tryDenoise = true
        let scanner = BarcodeScanner(options: opts)

        let results = try scanner.read(cgImage: image)
        let result = try #require(results.first)
        #expect(result.text == "ZXING_3_2_0_中文测试")
        #expect(result.gtin == nil)
        #expect(result.rotation == result.orientation)
        #expect(!result.extra.isEmpty)
        #expect(result == result)

        let encoded = try JSONEncoder().encode(result)
        let decoded = try JSONDecoder().decode(BarcodeResult.self, from: encoded)
        #expect(decoded == result)

        let zxiOpts = ZXIReaderOptions()
        #expect(zxiOpts.tryDenoise == false)
        zxiOpts.tryDenoise = true
        #expect(zxiOpts.tryDenoise == true)
    }
}
