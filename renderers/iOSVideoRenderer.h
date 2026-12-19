#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>
#import <VideoToolbox/VideoToolbox.h>
#import <CoreMedia/CoreMedia.h>

NS_ASSUME_NONNULL_BEGIN

@protocol iOSVideoRendererDelegate <NSObject>
@optional
- (void)videoRendererDidUpdateDimensions:(CGSize)size;
- (void)videoRendererDidUpdateFPS:(double)fps;
- (void)videoRendererDidReceiveFirstFrame;
@end

@interface iOSVideoRenderer : NSObject

@property (nonatomic, weak) id<iOSVideoRendererDelegate> delegate;
@property (nonatomic, readonly) AVSampleBufferDisplayLayer *displayLayer;
@property (nonatomic, readonly) CGSize currentDimensions;
@property (nonatomic, readonly) double currentFPS;
@property (nonatomic, readonly) BOOL isRendering;

- (instancetype)initWithDisplayLayer:(AVSampleBufferDisplayLayer *)layer;
- (void)processNALUData:(const uint8_t *)data length:(size_t)length ntpTime:(uint64_t)ntpTime hasMoreFrames:(BOOL)hasMoreFrames;
- (void)processNALUData:(const uint8_t *)data length:(size_t)length ntpTime:(uint64_t)ntpTime;
- (void)reset;
- (void)flush;

@end

NS_ASSUME_NONNULL_END
