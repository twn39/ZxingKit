// Copyright 2022 KURZ Digital Solutions GmbH
//
// SPDX-License-Identifier: Apache-2.0

#import <CoreGraphics/CoreGraphics.h>
#import "ZXIBarcodeWriter.h"
#import "ZXIWriterOptions.h"
#import "CreateBarcode.h"
#import "WriteBarcode.h"
#import "ImageView.h"
#import "ZXIFormatHelper.h"
#import "ZXIErrors.h"
#import <iostream>

using namespace ZXing;

static CGColorSpaceRef sharedWriterGrayColorSpace(void) {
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

static CGImageRef createCGImageFromOwnedImage(Image &&img) {
    int realWidth = img.width();
    int realHeight = img.height();
    int rowStride = img.rowStride();
    size_t dataSize = static_cast<size_t>(rowStride) * static_cast<size_t>(realHeight);
    if (realWidth <= 0 || realHeight <= 0 || dataSize == 0 || !img.data()) {
        return NULL;
    }

    // Zero-copy ownership transfer: CGDataProvider releases the moved ZXing::Image.
    auto *owned = new Image(std::move(img));
    CGDataProviderRef provider = CGDataProviderCreateWithData(
        owned,
        owned->data(),
        dataSize,
        [](void *info, const void *, size_t) {
            delete static_cast<Image *>(info);
        }
    );
    if (!provider) {
        delete owned;
        return NULL;
    }

    CGImageRef cgImg = CGImageCreate(realWidth,
                                     realHeight,
                                     8,
                                     8,
                                     rowStride,
                                     sharedWriterGrayColorSpace(),
                                     kCGBitmapByteOrderDefault,
                                     provider,
                                     NULL,
                                     NO,
                                     kCGRenderingIntentDefault);
    CGDataProviderRelease(provider);
    return cgImg;
}

@interface ZXIBarcodeWriter () {
    ZXIFormat _format;
    int _width;
    int _height;
    int _margin;
    int _ecLevel;
}
@property(nonatomic, strong, readwrite) ZXIWriterOptions *options;
@end

@implementation ZXIBarcodeWriter

- (instancetype)init {
    return [self initWithOptions:[[ZXIWriterOptions alloc] init]];
}

- (instancetype)initWithOptions:(ZXIWriterOptions *)options {
    self = [super init];
    if (self) {
        _options = options;
        _format = options.format;
        _width = options.width;
        _height = options.height;
        _margin = options.margin;
        _ecLevel = options.ecLevel;
    }
    return self;
}

- (CGImageRef)writeData:(NSData *)data
                  error:(NSError *__autoreleasing _Nullable *)error {
    if (!data || [data length] == 0) {
        SetNSError(error, ZXIWriterError, "Data is empty or nil");
        return nil;
    }
    const uint8_t *bytes = static_cast<const uint8_t *>([data bytes]);
    int length = static_cast<int>([data length]);
    if (!bytes || length <= 0) {
        SetNSError(error, ZXIWriterError, "Data pointer is NULL or length is non-positive");
        return nil;
    }
    try {
        CreatorOptions opts = [self makeCreatorOptions];
        Barcode barcode = CreateBarcodeFromBytes(bytes, length, opts);
        return [self renderBarcode:barcode error:error];
    } catch (std::exception &e) {
        SetNSError(error, ZXIWriterError, e.what());
        return nil;
    } catch (...) {
        SetNSError(error, ZXIWriterError, "An unknown error occurred during barcode byte encoding");
        return nil;
    }
}

- (CGImageRef)writeString:(NSString *)contents
                    error:(NSError *__autoreleasing _Nullable *)error {
    if (!contents) {
        SetNSError(error, ZXIWriterError, "Contents string is nil");
        return nil;
    }
    try {
        CreatorOptions opts = [self makeCreatorOptions];
        std::string content([contents UTF8String] ?: "");
        Barcode barcode = CreateBarcodeFromText(content, opts);
        return [self renderBarcode:barcode error:error];
    } catch (std::exception &e) {
        SetNSError(error, ZXIWriterError, e.what());
        return nil;
    } catch (...) {
        SetNSError(error, ZXIWriterError, "An unknown error occurred during barcode encoding");
        return nil;
    }
}

- (CreatorOptions)makeCreatorOptions {
    BarcodeFormat zf = BarcodeFormatFromZXIFormat(_format);
    std::string optStr = _ecLevel >= 0 ? ("ecLevel=" + std::to_string(_ecLevel)) : "";
    return CreatorOptions(zf, optStr);
}

- (CGImageRef)renderBarcode:(const Barcode &)barcode
                      error:(NSError *__autoreleasing _Nullable *)error {
    if (!barcode.isValid()) {
        SetNSError(error, ZXIWriterError, barcode.error().msg().c_str());
        return nil;
    }

    WriterOptions wOpts;
    if (_margin >= 0) {
        wOpts.addQuietZones(_margin > 0);
    }
    if (_width > 0 || _height > 0) {
        int symW = barcode.symbol().width();
        int symH = barcode.symbol().height();
        int pad = (_margin != 0 ? 8 : 0);
        int scaleW = (_width > 0 && symW > 0) ? (_width / (symW + pad)) : 0;
        int scaleH = (_height > 0 && symH > 0) ? (_height / (symH + pad)) : 0;
        int scale = 1;
        if (scaleW > 0 && scaleH > 0) {
            scale = std::min(scaleW, scaleH);
        } else {
            scale = std::max(1, std::max(scaleW, scaleH));
        }
        wOpts.scale(std::max(1, scale));
    }

    Image img = WriteBarcodeToImage(barcode, wOpts);
    return createCGImageFromOwnedImage(std::move(img));
}

@end
