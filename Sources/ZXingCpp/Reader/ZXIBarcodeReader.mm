// Copyright 2022 KURZ Digital Solutions GmbH
//
// SPDX-License-Identifier: Apache-2.0

#import "ZXIBarcodeReader.h"
#import "ReadBarcode.h"
#import "ImageView.h"
#import "Barcode.h"
#import "GTIN.h"
#import "ZXIFormatHelper.h"
#import "ZXIPosition+Helper.h"
#import "ZXIErrors.h"
#import <algorithm>

using namespace ZXing;

// Issue #6: Use Latin-1 fallback for non-UTF-8 content (binary payloads, legacy EAN encodings).
// Returning nil from NSString initWithBytes would crash the Swift bridge (non-optional String).
NSString *stringToNSString(const std::string &text) {
    if (text.empty()) { return @""; }
    NSString *s = [[NSString alloc] initWithBytes:text.data()
                                           length:text.size()
                                         encoding:NSUTF8StringEncoding];
    if (!s) {
        s = [[NSString alloc] initWithBytes:text.data()
                                     length:text.size()
                                   encoding:NSISOLatin1StringEncoding];
    }
    return s ?: @"";
}

ZXIGTIN *getGTIN(const ZXing::Barcode &barcode) {
    // Only attempt GTIN parsing for EAN/UPC barcode formats to avoid C++ exception overhead
    auto f = barcode.format();
    if (f != BarcodeFormat::EAN13 && f != BarcodeFormat::EAN8 &&
        f != BarcodeFormat::UPCA && f != BarcodeFormat::UPCE) {
        return nullptr;
    }
    try {
        auto country = GTIN::LookupCountryIdentifier(barcode.text(TextMode::Plain), barcode.format());
        auto addOn = GTIN::EanAddOn(barcode);
        return country.empty()
            ? nullptr
            : [[ZXIGTIN alloc]initWithCountry:stringToNSString(country)
                                        addOn:stringToNSString(addOn)
                                        price:stringToNSString(GTIN::Price(addOn))
                                  issueNumber:stringToNSString(GTIN::IssueNr(addOn))];
    } catch (...) {
        return nullptr;
    }
}

NSDictionary<NSString *, id> *getExtra(const ZXing::Barcode &barcode) {
    std::string json = barcode.extra();
    if (json.empty()) {
        return @{};
    }

    NSData *data = [NSData dataWithBytes:json.data() length:json.size()];
    NSError *jsonError = nil;
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonError];
    if (jsonError || ![obj isKindOfClass:[NSDictionary class]]) {
        return @{};
    }
    return (NSDictionary<NSString *, id> *)obj;
}

// Issue #8: Shared ROI pixel resolution — eliminates duplicated normalised/pixel coordinate logic.
struct ZXIPixelROI { int left, top, width, height; };

static ZXIPixelROI resolvePixelROI(CGRect cropRect, int fullWidth, int fullHeight) {
    ZXIPixelROI roi = {0, 0, fullWidth, fullHeight};
    if (CGRectIsEmpty(cropRect) || cropRect.size.width <= 0 || cropRect.size.height <= 0) {
        return roi;
    }
    // Detect normalised coordinates (all values in [0,1])
    if (cropRect.origin.x >= 0 && cropRect.origin.x <= 1.0 &&
        cropRect.origin.y >= 0 && cropRect.origin.y <= 1.0 &&
        cropRect.size.width <= 1.0 && cropRect.size.height <= 1.0) {
        roi.left   = static_cast<int>(cropRect.origin.x   * fullWidth);
        roi.top    = static_cast<int>(cropRect.origin.y   * fullHeight);
        roi.width  = static_cast<int>(cropRect.size.width  * fullWidth);
        roi.height = static_cast<int>(cropRect.size.height * fullHeight);
    } else {
        roi.left   = static_cast<int>(cropRect.origin.x);
        roi.top    = static_cast<int>(cropRect.origin.y);
        roi.width  = static_cast<int>(cropRect.size.width);
        roi.height = static_cast<int>(cropRect.size.height);
    }
    roi.left  = std::min(roi.left,  fullWidth  - 1);
    roi.top   = std::min(roi.top,   fullHeight - 1);
    roi.width = std::min(roi.width,  fullWidth  - roi.left);
    roi.height= std::min(roi.height, fullHeight - roi.top);
    return roi;
}

// Thread-safe process-wide CIContext per Apple Core Image best practices.
static CIContext *sharedCIContext(void) {
    static CIContext *context = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        context = [[CIContext alloc] initWithOptions:@{kCIContextWorkingColorSpace: [NSNull null]}];
    });
    return context;
}

struct CVPixelBufferReadLockGuard {
    CVPixelBufferRef buffer;
    explicit CVPixelBufferReadLockGuard(CVPixelBufferRef buf) : buffer(buf) {
        CVPixelBufferLockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
    }
    ~CVPixelBufferReadLockGuard() {
        CVPixelBufferUnlockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
    }
    CVPixelBufferReadLockGuard(const CVPixelBufferReadLockGuard&) = delete;
    CVPixelBufferReadLockGuard& operator=(const CVPixelBufferReadLockGuard&) = delete;
};

struct ZXIPixelFormatMapping {
    ImageFormat format;
    bool isPlanar;
    bool supported;
};

static ZXIPixelFormatMapping mapCVPixelFormat(OSType pixelFormat) {
    switch (pixelFormat) {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange:
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            return {ImageFormat::Lum, true, true};
        case kCVPixelFormatType_32BGRA:
            return {ImageFormat::BGRA, false, true};
        case kCVPixelFormatType_32ARGB:
            return {ImageFormat::ARGB, false, true};
        case kCVPixelFormatType_32RGBA:
            return {ImageFormat::RGBA, false, true};
        default:
            return {ImageFormat::None, false, false};
    }
}

@interface ZXIReaderOptions()
@property(nonatomic) ZXing::ReaderOptions cppOpts;
@end

@interface ZXIBarcodeReader() {
    ZXing::ReaderOptions _snapshotOpts;
}
@property(nonatomic, strong, readwrite) ZXIReaderOptions *options;
@end

@implementation ZXIBarcodeReader

- (instancetype)init {
    return [self initWithOptions:[[ZXIReaderOptions alloc] init]];
}

- (instancetype)initWithOptions:(ZXIReaderOptions*)options {
    self = [super init];
    if (self) {
        _options = options;
        _snapshotOpts = options.cppOpts;
    }
    return self;
}

- (NSArray<ZXIResult *> *)readCVPixelBuffer:(nonnull CVPixelBufferRef)pixelBuffer
                                      error:(NSError *__autoreleasing _Nullable *)error {
    return [self readCVPixelBuffer:pixelBuffer cropRect:CGRectZero error:error];
}

- (NSArray<ZXIResult *> *)readCVPixelBuffer:(nonnull CVPixelBufferRef)pixelBuffer
                                    cropRect:(CGRect)cropRect
                                       error:(NSError *__autoreleasing _Nullable *)error {
    if (!pixelBuffer) {
        SetNSError(error, ZXIReaderError, "Invalid CVPixelBuffer (NULL)");
        return nil;
    }

    auto mapping = mapCVPixelFormat(CVPixelBufferGetPixelFormatType(pixelBuffer));
    if (mapping.supported) {
        NSInteger cols = CVPixelBufferGetWidth(pixelBuffer);
        NSInteger rows = CVPixelBufferGetHeight(pixelBuffer);
        if (cols <= 0 || rows <= 0) {
            return @[];
        }
        NSInteger bytesPerRow = mapping.isPlanar
            ? CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
            : CVPixelBufferGetBytesPerRow(pixelBuffer);

        CVPixelBufferReadLockGuard lockGuard(pixelBuffer);
        const uint8_t *bytes = static_cast<const uint8_t *>(
            mapping.isPlanar
                ? CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0)
                : CVPixelBufferGetBaseAddress(pixelBuffer)
        );
        if (!bytes) {
            SetNSError(error, ZXIReaderError, "Failed to get base address of CVPixelBuffer");
            return nil;
        }
        ImageView imageView(bytes, static_cast<int>(cols), static_cast<int>(rows),
                            mapping.format, static_cast<int>(bytesPerRow), 0);
        return [self readImageView:imageView cropRect:cropRect error:error];
    }

    CIImage *ciImg = [[CIImage alloc] initWithCVImageBuffer:pixelBuffer];
    if (!ciImg) {
        SetNSError(error, ZXIReaderError, "Failed to convert CVPixelBuffer to CIImage");
        return nil;
    }
    return [self readCIImage:ciImg cropRect:cropRect error:error];
}

- (NSArray<ZXIResult *> *)readCMSampleBuffer:(nonnull CMSampleBufferRef)sampleBuffer
                                       error:(NSError *__autoreleasing _Nullable *)error {
    return [self readCMSampleBuffer:sampleBuffer cropRect:CGRectZero error:error];
}

- (NSArray<ZXIResult *> *)readCMSampleBuffer:(nonnull CMSampleBufferRef)sampleBuffer
                                     cropRect:(CGRect)cropRect
                                        error:(NSError *__autoreleasing _Nullable *)error {
    if (!sampleBuffer) {
        SetNSError(error, ZXIReaderError, "Invalid CMSampleBuffer (NULL)");
        return nil;
    }
    CVPixelBufferRef pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer);
    if (!pixelBuffer) {
        SetNSError(error, ZXIReaderError, "CMSampleBuffer does not contain a valid CVPixelBuffer");
        return nil;
    }
    return [self readCVPixelBuffer:pixelBuffer cropRect:cropRect error:error];
}

- (NSArray<ZXIResult *> *)readCIImage:(nonnull CIImage *)image
                                error:(NSError *__autoreleasing _Nullable *)error {
    return [self readCIImage:image cropRect:CGRectZero error:error];
}

- (NSArray<ZXIResult *> *)readCIImage:(nonnull CIImage *)image
                               cropRect:(CGRect)cropRect
                                  error:(NSError *__autoreleasing _Nullable *)error {
    if (!image) {
        SetNSError(error, ZXIReaderError, "Invalid CIImage (nil)");
        return nil;
    }
    CGImageRef cgImage = [sharedCIContext() createCGImage:image fromRect:image.extent];
    if (!cgImage) {
        SetNSError(error, ZXIReaderError, "Failed to create CGImage from CIImage");
        return nil;
    }
    auto results = [self readCGImage:cgImage cropRect:cropRect error:error];
    CGImageRelease(cgImage);
    return results;
}

- (NSArray<ZXIResult *> *)readCGImage:(nonnull CGImageRef)image
                                 error:(NSError *__autoreleasing _Nullable *)error {
    return [self readCGImage:image cropRect:CGRectZero error:error];
}

- (NSArray<ZXIResult *> *)readCGImage:(nonnull CGImageRef)image
                               cropRect:(CGRect)cropRect
                                  error:(NSError *__autoreleasing _Nullable *)error {
    if (!image) {
        SetNSError(error, ZXIReaderError, "Invalid CGImageRef (NULL)");
        return nil;
    }
    size_t fullCols = CGImageGetWidth(image);
    size_t fullRows = CGImageGetHeight(image);
    if (fullCols == 0 || fullRows == 0) {
        return @[];
    }

    // Issue #8: Use shared resolvePixelROI — eliminates the second copy of the normalised/pixel logic.
    ZXIPixelROI roi = resolvePixelROI(cropRect, static_cast<int>(fullCols), static_cast<int>(fullRows));
    size_t left = static_cast<size_t>(roi.left);
    size_t top = static_cast<size_t>(roi.top);
    size_t targetWidth = static_cast<size_t>(roi.width);
    size_t targetHeight = static_cast<size_t>(roi.height);
    BOOL isCropped = (targetWidth < fullCols || targetHeight < fullRows);

    std::vector<uint8_t> data(targetWidth * targetHeight);
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceGray();
    CGContextRef contextRef = CGBitmapContextCreate(data.data(),
                                                    targetWidth,
                                                    targetHeight,
                                                    8,
                                                    targetWidth,
                                                    colorSpace,
                                                    kCGBitmapByteOrderDefault);
    CGColorSpaceRelease(colorSpace);
    if (contextRef) {
        if (isCropped) {
            CGFloat drawY = -static_cast<CGFloat>(fullRows - top - targetHeight);
            CGContextDrawImage(contextRef, CGRectMake(-static_cast<CGFloat>(left), drawY, static_cast<CGFloat>(fullCols), static_cast<CGFloat>(fullRows)), image);
        } else {
            CGContextDrawImage(contextRef, CGRectMake(0, 0, static_cast<CGFloat>(fullCols), static_cast<CGFloat>(fullRows)), image);
        }
        CGContextRelease(contextRef);
    }

    ImageView imageView = ImageView(
              static_cast<const uint8_t *>(data.data()),
              static_cast<int>(targetWidth),
              static_cast<int>(targetHeight),
              ImageFormat::Lum);
    return [self readImageView:imageView cropRect:CGRectZero error:error];
}

- (NSArray<ZXIResult*> *)readImageView:(ImageView)imageView
                              cropRect:(CGRect)cropRect
                                 error:(NSError *__autoreleasing _Nullable *)error {
    try {
        ImageView targetView = imageView;
        if (!CGRectIsEmpty(cropRect) && cropRect.size.width > 0 && cropRect.size.height > 0) {
            // Issue #8: Use shared resolvePixelROI to avoid duplicated coordinate logic.
            ZXIPixelROI roi = resolvePixelROI(cropRect, imageView.width(), imageView.height());
            targetView = imageView.cropped(roi.left, roi.top, roi.width, roi.height);
        }
        Barcodes results = ReadBarcodes(targetView, _snapshotOpts);
        NSMutableArray* zxiResults = [NSMutableArray array];
        for (auto result: results) {
            // Issue #2: ZXing::Position (QuadrilateralI) has no isValid().
            // For any real detection, at least one corner will be non-zero.
            // Only generated/synthesized results with no detection may yield all-zero coordinates.
            auto& pos = result.position();
            BOOL hasValidPos = pos.topLeft().x != 0 || pos.topLeft().y != 0 ||
                               pos.topRight().x != 0 || pos.topRight().y != 0 ||
                               pos.bottomRight().x != 0 || pos.bottomRight().y != 0 ||
                               pos.bottomLeft().x != 0 || pos.bottomLeft().y != 0;
            [zxiResults addObject:
             [[ZXIResult alloc] init:stringToNSString(result.text())
                              format:ZXIFormatFromBarcodeFormat(result.format())
                               bytes:[[NSData alloc] initWithBytes:result.bytes().data() length:result.bytes().size()]
                            position:[[ZXIPosition alloc]initWithPosition: result.position()]
                            rotation:result.rotation()
                             ecLevel:stringToNSString(result.ecLevel())
                 symbologyIdentifier:stringToNSString(result.symbologyIdentifier())
                               extra:getExtra(result)
                        sequenceSize:result.sequenceSize()
                       sequenceIndex:result.sequenceIndex()
                          sequenceId:stringToNSString(result.sequenceId())
                          readerInit:result.readerInit()
                           lineCount:result.lineCount()
                                gtin:getGTIN(result)
                    hasValidPosition:hasValidPos]
             ];
        }
        return zxiResults;
    } catch(std::exception &e) {
        SetNSError(error, ZXIReaderError, e.what());
        return nil;
    } catch (...) {
        SetNSError(error, ZXIReaderError, "An unknown error occurred");
        return nil;
    }
}

@end
