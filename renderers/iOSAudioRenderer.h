#import <Foundation/Foundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <AVFoundation/AVFoundation.h>

NS_ASSUME_NONNULL_BEGIN

@protocol iOSAudioRendererDelegate <NSObject>
@optional
- (void)audioRendererDidStartPlaying;
- (void)audioRendererDidStopPlaying;
- (void)audioRendererDidChangeVolume:(float)volume;
@end

@interface iOSAudioRenderer : NSObject

@property (nonatomic, weak) id<iOSAudioRendererDelegate> delegate;
@property (nonatomic, readonly) BOOL isPlaying;
@property (nonatomic, assign) float volume;

- (instancetype)init;
- (void)setupWithCompressionType:(UInt8)ct sampleRate:(Float64)sampleRate channels:(UInt32)channels;
- (void)processAudioPacket:(const uint8_t *)data length:(size_t)length rtpTime:(uint32_t)rtpTime;
- (void)flush;
- (void)stop;
- (void)start;

@end

NS_ASSUME_NONNULL_END
