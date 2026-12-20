#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import "../renderers/iOSVideoRenderer.h"
#import "../renderers/iOSAudioRenderer.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, AirPlayServerState) {
    AirPlayServerStateStopped,
    AirPlayServerStateAdvertising,
    AirPlayServerStateConnectedMirroring,
    AirPlayServerStateConnectedAudioOnly,
    AirPlayServerStateError
};

typedef NS_ENUM(NSInteger, AirPlayReceiveMode) {
    AirPlayReceiveModeAudioVideo = 0,   // 画面 + 声音
    AirPlayReceiveModeVideoOnly = 1     // 仅画面（静音）
};

@protocol AirPlayServerManagerDelegate <NSObject>
@optional
- (void)airPlayServerStateDidChange:(AirPlayServerState)state;
- (void)airPlayServerDidConnectClientName:(NSString *)clientName model:(NSString *)model deviceId:(NSString *)deviceId;
- (void)airPlayServerDidDisconnect;
- (void)airPlayServerDidUpdateBitrate:(double)kbps fps:(double)fps;
- (void)airPlayServerDidUpdateResolution:(CGSize)resolution;
- (void)airPlayServerDidReceiveMetadata:(NSDictionary<NSString *, id> *)metadata;
- (void)airPlayServerDidStartHLSPlaybackWithPlayerLayer:(AVPlayerLayer *)playerLayer;
- (void)airPlayServerDidStopHLSPlayback;
@end

@interface AirPlayServerManager : NSObject

@property (nonatomic, weak) id<AirPlayServerManagerDelegate> delegate;
@property (nonatomic, readonly) AirPlayServerState state;
@property (nonatomic, readonly) AirPlayReceiveMode receiveMode;
@property (nonatomic, readonly) BOOL audioEnabled;
@property (nonatomic, readonly) BOOL isRunning;
@property (nonatomic, readonly) BOOL isConnected;
@property (nonatomic, copy) NSString *serverName;
@property (nonatomic, readonly, nullable) NSString *connectedClientName;
@property (nonatomic, readonly, nullable) NSString *connectedClientModel;
@property (nonatomic, readonly, nullable) NSString *localIPAddress;
@property (nonatomic, readonly) unsigned short serverPort;

@property (nonatomic, strong, readonly) iOSVideoRenderer *videoRenderer;
@property (nonatomic, strong, readonly) iOSAudioRenderer *audioRenderer;

+ (instancetype)sharedManager;

- (void)attachDisplayLayer:(AVSampleBufferDisplayLayer *)layer;
- (void)setReceiveMode:(AirPlayReceiveMode)mode;
- (BOOL)startServerWithName:(nullable NSString *)name error:(NSError **)error;
- (void)stopServer;
- (void)restartServer;

@end

NS_ASSUME_NONNULL_END
