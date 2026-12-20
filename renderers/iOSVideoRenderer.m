#import "iOSVideoRenderer.h"
#import "../src/AirCastDiag.h"

@interface iOSVideoRenderer () {
    AVSampleBufferDisplayLayer *_displayLayer;
    CMVideoFormatDescriptionRef _formatDesc;
    
    uint8_t *_spsData;
    size_t _spsSize;
    uint8_t *_ppsData;
    size_t _ppsSize;
    
    // FPS tracking
    NSUInteger _frameCount;
    NSTimeInterval _lastFPSTime;
    double _fps;
    
    BOOL _receivedFirstFrame;
    NSUInteger _consecutiveSkippedFrames;
}
@end

@implementation iOSVideoRenderer

- (instancetype)initWithDisplayLayer:(AVSampleBufferDisplayLayer *)layer {
    self = [super init];
    if (self) {
        _displayLayer = layer;
        _displayLayer.videoGravity = AVLayerVideoGravityResizeAspect;
        
        // Prevent display sleep during playback
        _displayLayer.preventsDisplaySleepDuringVideoPlayback = YES;
        
        _formatDesc = NULL;
        _spsData = NULL;
        _spsSize = 0;
        _ppsData = NULL;
        _ppsSize = 0;
        
        _frameCount = 0;
        _lastFPSTime = 0;
        _fps = 0.0;
        _receivedFirstFrame = NO;
    }
    return self;
}

- (void)dealloc {
    [self reset];
}

- (AVSampleBufferDisplayLayer *)displayLayer {
    return _displayLayer;
}

- (CGSize)currentDimensions {
    if (_formatDesc) {
        CMVideoDimensions dims = CMVideoFormatDescriptionGetDimensions(_formatDesc);
        return CGSizeMake(dims.width, dims.height);
    }
    return CGSizeZero;
}

- (double)currentFPS {
    return _fps;
}

- (BOOL)isRendering {
    return _receivedFirstFrame;
}

- (void)reset {
    @synchronized (self) {
        if (_formatDesc) {
            CFRelease(_formatDesc);
            _formatDesc = NULL;
        }
        if (_spsData) {
            free(_spsData);
            _spsData = NULL;
            _spsSize = 0;
        }
        if (_ppsData) {
            free(_ppsData);
            _ppsData = NULL;
            _ppsSize = 0;
        }
        _receivedFirstFrame = NO;
        _frameCount = 0;
        _fps = 0.0;
        _consecutiveSkippedFrames = 0;
    }
    [self flush];
}

- (void)flush {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self->_displayLayer flushAndRemoveImage];
    });
}

- (void)processNALUData:(const uint8_t *)data length:(size_t)length ntpTime:(uint64_t)ntpTime hasMoreFrames:(BOOL)hasMoreFrames {
    if (!data || length < 4) return;
    
    @synchronized (self) {
        [self _parseAndRenderBuffer:data length:length ntpTime:ntpTime hasMoreFrames:hasMoreFrames];
    }
}

- (void)processNALUData:(const uint8_t *)data length:(size_t)length ntpTime:(uint64_t)ntpTime {
    [self processNALUData:data length:length ntpTime:ntpTime hasMoreFrames:NO];
}

- (void)_parseAndRenderBuffer:(const uint8_t *)data length:(size_t)length ntpTime:(uint64_t)ntpTime hasMoreFrames:(BOOL)hasMoreFrames {
    // Parse Annex-B NAL units
    size_t offset = 0;
    
    typedef struct {
        size_t start;
        size_t len;
        uint8_t type;
    } NALUInfo;
    
    NALUInfo naluList[256];
    int naluCount = 0;
    
    while (offset + 3 < length) {
        size_t prefixLen = 0;
        if (data[offset] == 0 && data[offset+1] == 0) {
            if (data[offset+2] == 1) {
                prefixLen = 3;
            } else if (offset + 3 < length && data[offset+2] == 0 && data[offset+3] == 1) {
                prefixLen = 4;
            }
        }
        
        if (prefixLen > 0) {
            size_t naluStart = offset + prefixLen;
            if (naluCount > 0) {
                size_t prevLen = offset - naluList[naluCount - 1].start;
                while (prevLen > 0 && data[naluList[naluCount - 1].start + prevLen - 1] == 0) {
                    prevLen--;
                }
                naluList[naluCount - 1].len = prevLen;
            }
            if (naluCount < 256 && naluStart < length) {
                uint8_t naluType = data[naluStart] & 0x1F;
                naluList[naluCount].start = naluStart;
                naluList[naluCount].len = length - naluStart;
                naluList[naluCount].type = naluType;
                naluCount++;
            }
            offset += prefixLen;
        } else {
            offset++;
        }
    }
    
    if (naluCount == 0) {
        static int noNaluTick = 0;
        if (noNaluTick++ % 120 == 0) {
            AirCastDiag(@"[render] no Annex-B start codes found in buffer len=%zu first2=0x%02x%02x",
                        length, data[0], data[1]);
        }
        return;
    }
    
    if (naluCount > 0) {
        size_t lastLen = length - naluList[naluCount - 1].start;
        while (lastLen > 0 && data[naluList[naluCount - 1].start + lastLen - 1] == 0) {
            lastLen--;
        }
        naluList[naluCount - 1].len = lastLen;
    }
    
    BOOL hasKeyframe = NO;
    BOOL formatChanged = NO;
    
    for (int i = 0; i < naluCount; i++) {
        uint8_t type = naluList[i].type;
        const uint8_t *naluBytes = data + naluList[i].start;
        size_t naluLen = naluList[i].len;
        if (naluLen == 0) continue;
        
        if (type == 7) { // SPS
            if (self->_spsSize != naluLen || !self->_spsData || memcmp(self->_spsData, naluBytes, naluLen) != 0) {
                if (self->_spsData) free(self->_spsData);
                self->_spsData = (uint8_t *)malloc(naluLen);
                memcpy(self->_spsData, naluBytes, naluLen);
                self->_spsSize = naluLen;
                formatChanged = YES;
            }
        } else if (type == 8) { // PPS
            if (self->_ppsSize != naluLen || !self->_ppsData || memcmp(self->_ppsData, naluBytes, naluLen) != 0) {
                if (self->_ppsData) free(self->_ppsData);
                self->_ppsData = (uint8_t *)malloc(naluLen);
                memcpy(self->_ppsData, naluBytes, naluLen);
                self->_ppsSize = naluLen;
                formatChanged = YES;
            }
        } else if (type == 5) { // IDR (Keyframe)
            hasKeyframe = YES;
        }
    }
    
    // Create or update video format description
    if (formatChanged && self->_spsData && self->_ppsData) {
        if (self->_formatDesc) {
            CFRelease(self->_formatDesc);
            _formatDesc = NULL;
        }
        
        const uint8_t *parameterSetPointers[2] = { self->_spsData, self->_ppsData };
        const size_t parameterSetSizes[2] = { self->_spsSize, self->_ppsSize };
        
        OSStatus status = CMVideoFormatDescriptionCreateFromH264ParameterSets(
            kCFAllocatorDefault,
            2,
            parameterSetPointers,
            parameterSetSizes,
            4,
            &self->_formatDesc
        );
        
        AirCastDiag(@"[render] formatDesc create status=%d sps=%zu pps=%zu", (int)status, self->_spsSize, self->_ppsSize);
        if (status == noErr && self->_formatDesc) {
            CMVideoDimensions dims = CMVideoFormatDescriptionGetDimensions(self->_formatDesc);
            CGSize size = CGSizeMake(dims.width, dims.height);
            dispatch_async(dispatch_get_main_queue(), ^{
                if ([self->_delegate respondsToSelector:@selector(videoRendererDidUpdateDimensions:)]) {
                    [self->_delegate videoRendererDidUpdateDimensions:size];
                }
            });
        }
    }
    
    if (!self->_formatDesc) {
        static int noFmtTick = 0;
        if (noFmtTick++ % 120 == 0) {
            AirCastDiag(@"[render] DROP frame: no formatDesc (SPS=%@ PPS=%@) nals=%d types=%@",
                        self->_spsData ? @"Y" : @"N", self->_ppsData ? @"Y" : @"N", naluCount,
                        ({
                            NSMutableString *t = [NSMutableString string];
                            for (int k = 0; k < naluCount && k < 8; k++) [t appendFormat:@"%d,", naluList[k].type];
                            t;
                        }));
        }
        return;
    }
    
    // Reassemble NAL units into AVCC format (4-byte length prefix)
    size_t totalPayloadSize = 0;
    for (int i = 0; i < naluCount; i++) {
        uint8_t type = naluList[i].type;
        if (type != 7 && type != 8 && naluList[i].len > 0) {
            totalPayloadSize += 4 + naluList[i].len;
        }
    }
    
    if (totalPayloadSize == 0) return;
    
    uint8_t *avccBuffer = (uint8_t *)malloc(totalPayloadSize);
    if (!avccBuffer) return;
    
    size_t writeOffset = 0;
    for (int i = 0; i < naluCount; i++) {
        uint8_t type = naluList[i].type;
        if (type != 7 && type != 8 && naluList[i].len > 0) {
            uint32_t naluLenBig = CFSwapInt32HostToBig((uint32_t)naluList[i].len);
            memcpy(avccBuffer + writeOffset, &naluLenBig, 4);
            writeOffset += 4;
            memcpy(avccBuffer + writeOffset, data + naluList[i].start, naluList[i].len);
            writeOffset += naluList[i].len;
        }
    }
    
    CMBlockBufferRef blockBuffer = NULL;
    OSStatus status = CMBlockBufferCreateWithMemoryBlock(
        kCFAllocatorDefault,
        avccBuffer,
        totalPayloadSize,
        kCFAllocatorMalloc,
        NULL,
        0,
        totalPayloadSize,
        0,
        &blockBuffer
    );
    
    if (status != noErr || !blockBuffer) {
        free(avccBuffer);
        return;
    }
    
    CMSampleBufferRef sampleBuffer = NULL;
    CMSampleTimingInfo timingInfo;
    timingInfo.duration = kCMTimeInvalid;
    timingInfo.decodeTimeStamp = kCMTimeInvalid;
    timingInfo.presentationTimeStamp = kCMTimeInvalid;
    
    const size_t sampleSizes[1] = { totalPayloadSize };
    status = CMSampleBufferCreate(
        kCFAllocatorDefault,
        blockBuffer,
        TRUE,
        NULL,
        NULL,
        self->_formatDesc,
        1,
        1,
        &timingInfo,
        1,
        sampleSizes,
        &sampleBuffer
    );
    
    CFRelease(blockBuffer);
    
    if (status != noErr || !sampleBuffer) {
        return;
    }
    
    BOOL shouldDisplay = YES;
    if (!hasKeyframe && hasMoreFrames) {
        if (self->_consecutiveSkippedFrames < 3) {
            shouldDisplay = NO;
            self->_consecutiveSkippedFrames++;
        } else {
            self->_consecutiveSkippedFrames = 0;
        }
    } else {
        self->_consecutiveSkippedFrames = 0;
    }
    
    CFArrayRef attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, YES);
    if (attachments && CFArrayGetCount(attachments) > 0) {
        CFMutableDictionaryRef dict = (CFMutableDictionaryRef)CFArrayGetValueAtIndex(attachments, 0);
        if (shouldDisplay) {
            CFDictionarySetValue(dict, kCMSampleAttachmentKey_DisplayImmediately, kCFBooleanTrue);
            CFDictionarySetValue(dict, kCMSampleAttachmentKey_DoNotDisplay, kCFBooleanFalse);
        } else {
            CFDictionarySetValue(dict, kCMSampleAttachmentKey_DisplayImmediately, kCFBooleanFalse);
            CFDictionarySetValue(dict, kCMSampleAttachmentKey_DoNotDisplay, kCFBooleanTrue);
        }
        CFDictionarySetValue(dict, kCMSampleAttachmentKey_EarlierDisplayTimesAllowed, kCFBooleanTrue);
        if (!hasKeyframe) {
            CFDictionarySetValue(dict, kCMSampleAttachmentKey_NotSync, kCFBooleanTrue);
            CFDictionarySetValue(dict, kCMSampleAttachmentKey_DependsOnOthers, kCFBooleanTrue);
        } else {
            CFDictionarySetValue(dict, kCMSampleAttachmentKey_NotSync, kCFBooleanFalse);
            CFDictionarySetValue(dict, kCMSampleAttachmentKey_DependsOnOthers, kCFBooleanFalse);
        }
    }
    
    if ((hasKeyframe && hasMoreFrames) || self->_displayLayer.status == AVQueuedSampleBufferRenderingStatusFailed) {
        [self->_displayLayer flush];
    }
    
    [self->_displayLayer enqueueSampleBuffer:sampleBuffer];
    CFRelease(sampleBuffer);
    
    if (!self->_receivedFirstFrame) {
        self->_receivedFirstFrame = YES;
        dispatch_async(dispatch_get_main_queue(), ^{
            if ([self->_delegate respondsToSelector:@selector(videoRendererDidReceiveFirstFrame)]) {
                [self->_delegate videoRendererDidReceiveFirstFrame];
            }
        });
    }
    
    // FPS calculation
    self->_frameCount++;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (self->_lastFPSTime == 0) {
        self->_lastFPSTime = now;
    } else if (now - self->_lastFPSTime >= 1.0) {
        self->_fps = (double)self->_frameCount / (now - self->_lastFPSTime);
        self->_frameCount = 0;
        self->_lastFPSTime = now;
        double currentFPS = self->_fps;
        dispatch_async(dispatch_get_main_queue(), ^{
            if ([self->_delegate respondsToSelector:@selector(videoRendererDidUpdateFPS:)]) {
                [self->_delegate videoRendererDidUpdateFPS:currentFPS];
            }
        });
    }
}

@end
