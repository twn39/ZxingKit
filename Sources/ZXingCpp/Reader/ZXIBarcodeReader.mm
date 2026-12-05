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
#import <cstring>
#import <memory>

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

    NSData *data = [NSData dataWithBytesNoCopy:const_cast<char *>(json.data())
                                        length:json.size()
                                  freeWhenDone:NO];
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
    roi.left   = std::max(0, std::min(roi.left,  fullWidth  - 1));
    roi.top    = std::max(0, std::min(roi.top,   fullHeight - 1));
    roi.width  = std::max(1, std::min(roi.width,  fullWidth  - roi.left));
    roi.height = std::max(1, std::min(roi.height, fullHeight - roi.top));
    return roi;
}

// Thread-safe process-wide CIContext and grayscale CGColorSpace per Apple best practices.
static CIContext *sharedCIContext(void) {
    static CIContext *context = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        context = [[CIContext alloc] initWithOptions:@{
            kCIContextCacheIntermediates: @NO
        }];
    });
    return context;
}

static CGColorSpaceRef sharedGrayColorSpace(void) {
    static CGColorSpaceRef colorSpace = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        colorSpace = CGColorSpaceCreateWithName(kCGColorSpaceGenericGrayGamma2_2);
        if (!colorSpace) {
            colorSpace = CGColorSpaceCreateDeviceGray();
        }
    });
    return colorSpace;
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
        case kCVPixelFormatType_OneComponent8:
            return {ImageFormat::Lum, false, true};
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

    // Zero-copy fast paths: Apple guarantees CIImage.pixelBuffer / CIImage.CGImage are
    // non-nil only when backed directly by an untransformed/uncropped buffer or CGImage.
    if (image.pixelBuffer != NULL) {
        return [self readCVPixelBuffer:image.pixelBuffer cropRect:cropRect error:error];
    }
    if (image.CGImage != NULL) {
        return [self readCGImage:image.CGImage cropRect:cropRect error:error];
    }

    CGRect extent = image.extent;
    if (CGRectIsEmpty(extent) || CGRectIsInfinite(extent)) {
        SetNSError(error, ZXIReaderError, "Invalid CIImage extent (empty or infinite)");
        return nil;
    }

    int fullWidth = static_cast<int>(CGRectGetWidth(extent));
    int fullHeight = static_cast<int>(CGRectGetHeight(extent));
    if (fullWidth <= 0 || fullHeight <= 0) {
        SetNSError(error, ZXIReaderError, "Invalid CIImage dimensions");
        return nil;
    }

    ZXIPixelROI roi = resolvePixelROI(cropRect, fullWidth, fullHeight);
    // Align rowBytes to 64 bytes to satisfy Metal/CoreImage software renderer stride requirements
    // for single-channel kCIFormatL8 bitmaps (e.g. widths not divisible by 4/16/64).
    size_t rowBytes = (static_cast<size_t>(roi.width) + 63) & ~static_cast<size_t>(63);
    size_t byteCount = rowBytes * static_cast<size_t>(roi.height);
    auto data = std::make_unique_for_overwrite<uint8_t[]>(byteCount);

    // Core Image bounds use bottom-left origin while render:toBitmap: writes rows top-to-bottom.
    CGFloat ciOriginY = extent.origin.y + (extent.size.height - roi.top - roi.height);
    CGRect renderBounds = CGRectMake(
        extent.origin.x + roi.left,
        ciOriginY,
        roi.width,
        roi.height
    );

    [sharedCIContext() render:image
                     toBitmap:data.get()
                     rowBytes:static_cast<ptrdiff_t>(rowBytes)
                       bounds:renderBounds
                       format:kCIFormatL8
                   colorSpace:sharedGrayColorSpace()];

    ImageView imageView(data.get(), roi.width, roi.height, ImageFormat::Lum,
                        static_cast<int>(rowBytes), 0);
    return [self readImageView:imageView cropRect:CGRectZero error:error];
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

    size_t byteCount = targetWidth * targetHeight;
    auto data = std::make_unique_for_overwrite<uint8_t[]>(byteCount);
    CGImageAlphaInfo alphaInfo = CGImageGetAlphaInfo(image);
    bool hasAlpha = (alphaInfo != kCGImageAlphaNone &&
                     alphaInfo != kCGImageAlphaNoneSkipFirst &&
                     alphaInfo != kCGImageAlphaNoneSkipLast);
    if (hasAlpha) {
        // Composite transparent-background barcodes (e.g. transparent PNG QR codes) onto white.
        std::memset(data.get(), 0xFF, byteCount);
    }

    CGContextRef contextRef = CGBitmapContextCreate(data.get(),
                                                    targetWidth,
                                                    targetHeight,
                                                    8,
                                                    targetWidth,
                                                    sharedGrayColorSpace(),
                                                    kCGBitmapByteOrderDefault);
    if (contextRef) {
        CGContextSetInterpolationQuality(contextRef, kCGInterpolationNone);
        if (isCropped) {
            CGFloat drawY = -static_cast<CGFloat>(fullRows - top - targetHeight);
            CGContextDrawImage(contextRef, CGRectMake(-static_cast<CGFloat>(left), drawY, static_cast<CGFloat>(fullCols), static_cast<CGFloat>(fullRows)), image);
        } else {
            CGContextDrawImage(contextRef, CGRectMake(0, 0, static_cast<CGFloat>(fullCols), static_cast<CGFloat>(fullRows)), image);
        }
        CGContextRelease(contextRef);
    }

    ImageView imageView(data.get(),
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
        NSMutableArray* zxiResults = [NSMutableArray arrayWithCapacity:results.size()];
        for (const auto& result : results) {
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
