#import "AirPlayServerManager.h"
#import <ifaddrs.h>
#import <arpa/inet.h>
#import <CommonCrypto/CommonDigest.h>

// Core C headers from UxPlay
#include "raop.h"
#include "dnssd.h"
#include "logger.h"
#include "stream.h"
#include "utils.h"
#include "airplay_video.h"

static AirPlayServerManager *s_sharedManager = nil;

// Forward declarations of C callbacks for raop_callbacks_t
static void cb_conn_init(void *cls);
static void cb_conn_destroy(void *cls);
static void cb_conn_reset(void *cls, int reason);
static void cb_conn_feedback(void *cls);
static void cb_audio_process(void *cls, raop_ntp_t *ntp, audio_decode_struct *data);
static void cb_video_process(void *cls, raop_ntp_t *ntp, video_decode_struct *data);
static void cb_video_pause(void *cls);
static void cb_video_resume(void *cls);
static void cb_video_reset(void *cls, reset_type_t reset_type);
static void cb_audio_flush(void *cls);
static void cb_video_flush(void *cls);
static double cb_audio_set_client_volume(void *cls);
static void cb_audio_set_volume(void *cls, float volume);
static void cb_audio_set_metadata(void *cls, const void *buffer, int buflen);
static void cb_audio_set_coverart(void *cls, const void *buffer, int buflen);
static void cb_audio_stop_coverart_rendering(void *cls);
static void cb_audio_remote_control_id(void *cls, const char *dacp_id, const char *active_remote_header);
static void cb_audio_set_progress(void *cls, uint32_t *start, uint32_t *curr, uint32_t *end);
static void cb_audio_get_format(void *cls, unsigned char *ct, unsigned short *spf, bool *usingScreen, bool *isMedia, uint64_t *audioFormat);
static void cb_video_report_size(void *cls, float *width_source, float *height_source, float *width, float *height);
static void cb_mirror_video_running(void *cls, bool is_running);
static void cb_report_client_request(void *cls, char *deviceid, char *model, char *name, bool *admit);
static void cb_display_pin(void *cls, char *pin);
static void cb_register_client(void *cls, const char *device_id, const char *pk_str, const char *name);
static bool cb_check_register(void *cls, const char *pk_str);
static const char* cb_passwd(void *cls, int *len);
static void cb_export_dacp(void *cls, const char *active_remote, const char *dacp_id);
static int cb_video_set_codec(void *cls, video_codec_t codec);
static void cb_on_video_play(void *cls, const char *location, const float start_position);
static void cb_on_video_scrub(void *cls, const float position);
static void cb_on_video_rate(void *cls, const float rate);
static void cb_on_video_stop(void *cls);
static void cb_on_video_acquire_playback_info(void *cls, playback_info_t *playback_video);
static float cb_on_video_playlist_remove(void *cls);
static void cb_get_custom_profile(void *cls, const char **custom_profile);

@interface AirPlayServerManager () <iOSVideoRendererDelegate, iOSAudioRendererDelegate, NSNetServiceBrowserDelegate> {
    raop_t *_raop;
    dnssd_t *_dnssd;
    
    NSNetServiceBrowser *_permissionTriggerBrowser;
    
    unsigned short _serverPort;
    uint8_t _macAddress[6];
    char _macStr[18];
    char _macNoColonStr[13];
    
    dispatch_queue_t _serverQueue;
}

@property (nonatomic, readwrite) AirPlayServerState state;
@property (nonatomic, readwrite) AirPlayReceiveMode receiveMode;
@property (nonatomic, readwrite) BOOL isRunning;
@property (nonatomic, readwrite) BOOL isConnected;
@property (nonatomic, readwrite, nullable) NSString *connectedClientName;
@property (nonatomic, readwrite, nullable) NSString *connectedClientModel;
@property (nonatomic, strong, readwrite) iOSVideoRenderer *videoRenderer;
@property (nonatomic, strong, readwrite) iOSAudioRenderer *audioRenderer;
@property (nonatomic, strong, nullable) AVPlayer *hlsPlayer;
@property (nonatomic, strong, nullable) AVPlayerLayer *hlsPlayerLayer;
@property (nonatomic, strong, nullable) id hlsTimeObserver;

@end

@implementation AirPlayServerManager

+ (instancetype)sharedManager {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        s_sharedManager = [[AirPlayServerManager alloc] init];
    });
    return s_sharedManager;
}

static NSString *const kAirCastServerNameKey = @"AirCastServerName";
static NSString *const kAirCastReceiveModeKey = @"AirCastReceiveMode";

- (instancetype)init {
    self = [super init];
    if (self) {
        _state = AirPlayServerStateStopped;
        _isRunning = NO;
        _isConnected = NO;
        
        NSString *deviceName = [UIDevice currentDevice].name;
        if (!deviceName || deviceName.length == 0) {
            deviceName = ([UIDevice currentDevice].userInterfaceIdiom == UIUserInterfaceIdiomPad) ? @"iPad" : @"iPhone";
        }
        
        NSString *savedName = [[NSUserDefaults standardUserDefaults] stringForKey:kAirCastServerNameKey];
        if (savedName && savedName.length > 0) {
            _serverName = [savedName copy];
        } else {
            _serverName = [deviceName copy];
        }
        
        // 默认画面+声音；读取持久化模式
        NSInteger savedMode = [[NSUserDefaults standardUserDefaults] integerForKey:kAirCastReceiveModeKey];
        _receiveMode = (savedMode == (NSInteger)AirPlayReceiveModeVideoOnly) ? AirPlayReceiveModeVideoOnly : AirPlayReceiveModeAudioVideo;
        
        _serverQueue = dispatch_queue_create("com.yuki1018.airplay.server_ctrl", DISPATCH_QUEUE_SERIAL);
        
        _audioRenderer = [[iOSAudioRenderer alloc] init];
        _audioRenderer.delegate = self;
        
        [self _generateDeviceMAC];
    }
    return self;
}

- (void)attachDisplayLayer:(AVSampleBufferDisplayLayer *)layer {
    _videoRenderer = [[iOSVideoRenderer alloc] initWithDisplayLayer:layer];
    _videoRenderer.delegate = self;
}

- (void)_generateDeviceMAC {
    NSString *uuid = [[[UIDevice currentDevice] identifierForVendor] UUIDString];
    if (!uuid) uuid = @"AirPlay-Default-Hardware-ID";
    
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(uuid.UTF8String, (CC_LONG)strlen(uuid.UTF8String), hash);
    
    // Locally administered unicast MAC: bit 1 = 1, bit 0 = 0
    hash[0] = (hash[0] & 0xFE) | 0x02;
    memcpy(_macAddress, hash, 6);
    
    snprintf(_macStr, sizeof(_macStr), "%02x:%02x:%02x:%02x:%02x:%02x",
             _macAddress[0], _macAddress[1], _macAddress[2],
             _macAddress[3], _macAddress[4], _macAddress[5]);
             
    snprintf(_macNoColonStr, sizeof(_macNoColonStr), "%02X%02X%02X%02X%02X%02X",
             _macAddress[0], _macAddress[1], _macAddress[2],
             _macAddress[3], _macAddress[4], _macAddress[5]);
}

- (NSString *)localIPAddress {
    NSString *address = @"127.0.0.1";
    struct ifaddrs *interfaces = NULL;
    struct ifaddrs *temp_addr = NULL;
    int success = getifaddrs(&interfaces);
    
    if (success == 0) {
        temp_addr = interfaces;
        while (temp_addr != NULL) {
            if (temp_addr->ifa_addr->sa_family == AF_INET) {
                if ([[NSString stringWithUTF8String:temp_addr->ifa_name] isEqualToString:@"en0"]) {
                    address = [NSString stringWithUTF8String:inet_ntoa(((struct sockaddr_in *)temp_addr->ifa_addr)->sin_addr)];
                    break;
                }
            }
            temp_addr = temp_addr->ifa_next;
        }
    }
    freeifaddrs(interfaces);
    return address;
}

- (unsigned short)serverPort {
    return _serverPort;
}

- (void)setServerName:(NSString *)serverName {
    if (serverName && serverName.length > 0) {
        _serverName = [serverName copy];
        [[NSUserDefaults standardUserDefaults] setObject:_serverName forKey:kAirCastServerNameKey];
        [[NSUserDefaults standardUserDefaults] synchronize];
    }
}

- (BOOL)startServerWithName:(nullable NSString *)name error:(NSError **)error {
    if (_isRunning) {
        [self stopServer];
    }
    
    if (name && name.length > 0) {
        self.serverName = name;
    }
    
    [self _triggerLocalNetworkPermission];
    
    __block BOOL success = YES;
    dispatch_sync(_serverQueue, ^{
        // 1. Initialize DNS-SD public structure (required by raop_handlers.h for GET /info)
        int dnssd_err = 0;
        const char *srvNameStr = self->_serverName.UTF8String;
        self->_dnssd = dnssd_init(srvNameStr, strlen(srvNameStr), (char *)self->_macAddress, 6, 0 /* pin_pw = 0 */, &dnssd_err);
        if (!self->_dnssd || dnssd_err != 0) {
            NSLog(@"[AirPlay] dnssd_init failed: %d", dnssd_err);
            self.state = AirPlayServerStateError;
            success = NO;
            return;
        }
        
        // Ensure legacy pairing bit 27 is ON so AirPlay clients use standard SRP/FairPlay auth
        dnssd_set_airplay_features(self->_dnssd, 27, 1);
        // CRITICAL: advertise Video (bit 0) + HTTP Live Streaming video (bit 4).
        // Without these, iOS only sees an audio/AirTunes receiver and never sends
        // an AirPlay video /play request -> black screen with 0fps.
        dnssd_set_airplay_features(self->_dnssd, 0, 1);
        dnssd_set_airplay_features(self->_dnssd, 4, 1);
        
        // 2. Build full RAOP callback table matching UxPlay
        raop_callbacks_t cbs;
        memset(&cbs, 0, sizeof(cbs));
        cbs.cls = (__bridge void *)self;
        cbs.conn_init = cb_conn_init;
        cbs.conn_destroy = cb_conn_destroy;
        cbs.conn_reset = cb_conn_reset;
        cbs.conn_feedback = cb_conn_feedback;
        cbs.audio_process = cb_audio_process;
        cbs.video_process = cb_video_process;
        cbs.video_pause = cb_video_pause;
        cbs.video_resume = cb_video_resume;
        cbs.video_reset = cb_video_reset;
        cbs.audio_flush = cb_audio_flush;
        cbs.video_flush = cb_video_flush;
        cbs.audio_set_client_volume = cb_audio_set_client_volume;
        cbs.audio_set_volume = cb_audio_set_volume;
        cbs.audio_set_metadata = cb_audio_set_metadata;
        cbs.audio_set_coverart = cb_audio_set_coverart;
        cbs.audio_stop_coverart_rendering = cb_audio_stop_coverart_rendering;
        cbs.audio_remote_control_id = cb_audio_remote_control_id;
        cbs.audio_set_progress = cb_audio_set_progress;
        cbs.audio_get_format = cb_audio_get_format;
        cbs.video_report_size = cb_video_report_size;
        cbs.mirror_video_running = cb_mirror_video_running;
        cbs.report_client_request = cb_report_client_request;
        cbs.display_pin = cb_display_pin;
        cbs.register_client = cb_register_client;
        cbs.check_register = cb_check_register;
        cbs.passwd = cb_passwd;
        cbs.export_dacp = cb_export_dacp;
        cbs.video_set_codec = cb_video_set_codec;
        cbs.on_video_play = cb_on_video_play;
        cbs.on_video_scrub = cb_on_video_scrub;
        cbs.on_video_rate = cb_on_video_rate;
        cbs.on_video_stop = cb_on_video_stop;
        cbs.on_video_acquire_playback_info = cb_on_video_acquire_playback_info;
        cbs.on_video_playlist_remove = cb_on_video_playlist_remove;
        cbs.get_custom_profile = cb_get_custom_profile;
        
        self->_raop = raop_init(&cbs);
        if (!self->_raop) {
            NSLog(@"[AirPlay] raop_init failed");
            dnssd_destroy(self->_dnssd);
            self->_dnssd = NULL;
            self.state = AirPlayServerStateError;
            success = NO;
            return;
        }
        
        NSString *docDir = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        NSString *keyPath = [docDir stringByAppendingPathComponent:@"airplay_keyfile"];
        if (raop_init2(self->_raop, 1 /* nohold */, self->_macStr, keyPath.UTF8String) != 0) {
            NSLog(@"[AirPlay] raop_init2 failed");
            raop_destroy(self->_raop);
            self->_raop = NULL;
            dnssd_destroy(self->_dnssd);
            self->_dnssd = NULL;
            self.state = AirPlayServerStateError;
            success = NO;
            return;
        }

        // High resolution 1080p, 60fps, low latency plist config
        raop_set_plist(self->_raop, "width", 1920);
        raop_set_plist(self->_raop, "height", 1080);
        raop_set_plist(self->_raop, "refreshRate", 60);
        raop_set_plist(self->_raop, "maxFPS", 60);
        raop_set_plist(self->_raop, "overscanned", 0);
        raop_set_plist(self->_raop, "audio_delay_micros", 10000);
        // Accept AirPlay video / HLS sessions (OpminiScreen AirPlay output uses this path)
        raop_set_plist(self->_raop, "hls", 1);
        
        // Port configuration
        unsigned short tcp_ports[3] = { 0, 7000, 0 };
        unsigned short udp_ports[3] = { 0, 0, 0 };
        raop_set_tcp_ports(self->_raop, tcp_ports);
        raop_set_udp_ports(self->_raop, udp_ports);
        
        // Start HTTP/RTSP server: try standard AirPlay port 7000, then 5000, then OS dynamic
        // Note: raop_start_httpd returns > 0 (1) on success, <= 0 on failure!
        unsigned short httpdPort = 7000;
        int startRes = raop_start_httpd(self->_raop, &httpdPort);
        if (startRes <= 0) {
            NSLog(@"[AirPlay] Port 7000 unavailable (%d), trying 5000...", startRes);
            httpdPort = 5000;
            startRes = raop_start_httpd(self->_raop, &httpdPort);
            if (startRes <= 0) {
                NSLog(@"[AirPlay] Port 5000 unavailable (%d), using dynamic port 0...", startRes);
                httpdPort = 0;
                startRes = raop_start_httpd(self->_raop, &httpdPort);
                if (startRes <= 0) {
                    NSLog(@"[AirPlay] raop_start_httpd failed completely with error code %d", startRes);
                    raop_destroy(self->_raop);
                    self->_raop = NULL;
                    dnssd_destroy(self->_dnssd);
                    self->_dnssd = NULL;
                    self.state = AirPlayServerStateError;
                    success = NO;
                    return;
                }
            }
        }
        
        self->_serverPort = httpdPort;
        raop_set_port(self->_raop, httpdPort);
        
        // 3. Link dnssd and raop (sets dynamic Ed25519 PK on dnssd)
        raop_set_dnssd(self->_raop, self->_dnssd);
        
        // 4. Register native Bonjour services via DNSServiceRegister (as in UxPlay & AirAP)
        int raopErr = dnssd_register_raop(self->_dnssd, httpdPort);
        int airplayErr = dnssd_register_airplay(self->_dnssd, httpdPort);
        if (raopErr != 0 || airplayErr != 0) {
            NSLog(@"[AirPlay] Warning: dnssd registration returned raop=%d, airplay=%d", raopErr, airplayErr);
        } else {
            NSLog(@"[AirPlay] Bonjour registered successfully: name='%@' port=%u", self->_serverName, httpdPort);
        }
        
        self->_isRunning = YES;
        self.state = AirPlayServerStateAdvertising;
        NSLog(@"[AirPlay] Server running! Name: '%@', Port: %u, IP: %@", self->_serverName, httpdPort, [self localIPAddress]);
    });
    
    return success;
}

- (void)_triggerLocalNetworkPermission {
    _permissionTriggerBrowser = [[NSNetServiceBrowser alloc] init];
    _permissionTriggerBrowser.delegate = self;
    [_permissionTriggerBrowser searchForServicesOfType:@"_airplay._tcp" inDomain:@""];
    
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self->_permissionTriggerBrowser stop];
        self->_permissionTriggerBrowser = nil;
    });
}

- (void)stopServer {
    dispatch_sync(_serverQueue, ^{
        if (self->_dnssd) {
            dnssd_unregister_raop(self->_dnssd);
            dnssd_unregister_airplay(self->_dnssd);
            dnssd_destroy(self->_dnssd);
            self->_dnssd = NULL;
        }
        if (self->_raop) {
            raop_stop_httpd(self->_raop);
            raop_destroy(self->_raop);
            self->_raop = NULL;
        }
        self->_isRunning = NO;
        self->_isConnected = NO;
        self.state = AirPlayServerStateStopped;
    });
    
    [_videoRenderer reset];
    [_audioRenderer stop];
    [self stopHLSPlayback];
}

- (void)restartServer {
    NSString *currentName = [_serverName copy];
    [self stopServer];
    [self startServerWithName:currentName error:nil];
}

- (void)setReceiveMode:(AirPlayReceiveMode)mode {
    if (_receiveMode == mode) return;
    _receiveMode = mode;
    [[NSUserDefaults standardUserDefaults] setInteger:(NSInteger)mode forKey:kAirCastReceiveModeKey];
    [[NSUserDefaults standardUserDefaults] synchronize];
    
    if (mode == AirPlayReceiveModeVideoOnly) {
        // 切到仅画面：立即停掉音频队列，避免残留声音
        [_audioRenderer stop];
        NSLog(@"[AirCast] receive mode -> video only (audio muted)");
    } else {
        NSLog(@"[AirCast] receive mode -> video + audio");
    }
}

- (BOOL)audioEnabled {
    return _receiveMode == AirPlayReceiveModeAudioVideo;
}

- (void)setState:(AirPlayServerState)state {
    _state = state;
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([self->_delegate respondsToSelector:@selector(airPlayServerStateDidChange:)]) {
            [self->_delegate airPlayServerStateDidChange:state];
        }
    });
}

#pragma mark - Internal Callbacks Routing

- (void)handleConnInit {
    _isConnected = YES;
    self.state = AirPlayServerStateConnectedMirroring;
}

- (void)handleConnDestroy {
    // A short-lived HTTP /play connection is torn down right after handing us the
    // HLS URL. Do not treat that as the end of an HLS playback session.
    _isConnected = NO;
    _connectedClientName = nil;
    _connectedClientModel = nil;
    self.state = self.hlsPlayer ? AirPlayServerStateConnectedMirroring : AirPlayServerStateAdvertising;
    
    [_videoRenderer reset];
    [_audioRenderer flush];
    
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([self->_delegate respondsToSelector:@selector(airPlayServerDidDisconnect)]) {
            [self->_delegate airPlayServerDidDisconnect];
        }
    });
}

- (void)handleClientRequestWithName:(NSString *)name model:(NSString *)model deviceId:(NSString *)deviceId {
    _connectedClientName = name;
    _connectedClientModel = model;
    
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([self->_delegate respondsToSelector:@selector(airPlayServerDidConnectClientName:model:deviceId:)]) {
            [self->_delegate airPlayServerDidConnectClientName:name model:model deviceId:deviceId];
        }
    });
}

- (void)handleAudioMetadata:(const void *)buffer length:(int)buflen {
    if (!buffer || buflen < 8) return;
    
    NSMutableDictionary *metadata = [NSMutableDictionary dictionary];
    const unsigned char *ptr = (const unsigned char *)buffer;
    int remaining = buflen;
    
    // Parse DMAP tags if present (e.g. mlit item)
    if (remaining >= 8 && memcmp(ptr, "mlit", 4) == 0) {
        ptr += 8;
        remaining -= 8;
        
        while (remaining >= 8) {
            char tag[5] = {0};
            memcpy(tag, ptr, 4);
            int itemLen = ((int)ptr[4] << 24) | ((int)ptr[5] << 16) | ((int)ptr[6] << 8) | (int)ptr[7];
            ptr += 8;
            remaining -= 8;
            
            if (itemLen < 0 || itemLen > remaining) break;
            
            NSString *valStr = [[NSString alloc] initWithBytes:ptr length:itemLen encoding:NSUTF8StringEncoding];
            if (valStr) {
                if (strcmp(tag, "minm") == 0) metadata[@"title"] = valStr;
                else if (strcmp(tag, "asar") == 0) metadata[@"artist"] = valStr;
                else if (strcmp(tag, "asal") == 0) metadata[@"album"] = valStr;
            }
            
            ptr += itemLen;
            remaining -= itemLen;
        }
    }
    
    if (metadata.count > 0) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if ([self->_delegate respondsToSelector:@selector(airPlayServerDidReceiveMetadata:)]) {
                [self->_delegate airPlayServerDidReceiveMetadata:metadata];
            }
        });
    }
}

- (void)handleAudioCoverart:(UIImage *)image {
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([self->_delegate respondsToSelector:@selector(airPlayServerDidReceiveMetadata:)]) {
            [self->_delegate airPlayServerDidReceiveMetadata:@{ @"coverart": image }];
        }
    });
}

// Silent teardown of the current HLS player WITHOUT notifying the delegate.
// Used right before installing a brand-new player so that no queued "stop"
// delegate can arrive later and rip the newly-added layer off the screen.
- (void)_cleanupHLSPlayer {
    AVPlayer *player = self.hlsPlayer;
    if (player) {
        if (self.hlsTimeObserver) {
            [player removeTimeObserver:self.hlsTimeObserver];
            self.hlsTimeObserver = nil;
        }
        [player pause];
        [player replaceCurrentItemWithPlayerItem:nil];
    }
    self.hlsPlayer = nil;
    self.hlsPlayerLayer = nil;
}

- (void)stopHLSPlayback {
    [self _cleanupHLSPlayer];

    if ([self.delegate respondsToSelector:@selector(airPlayServerDidStopHLSPlayback)]) {
        // Must be synchronous on the main thread. dispatch_async here was the
        // black-screen race: the queued stop ran AFTER a new layer was added
        // and removed it, leaving a playing-but-invisible AVPlayerLayer.
        if ([NSThread isMainThread]) {
            [self.delegate airPlayServerDidStopHLSPlayback];
        } else {
            dispatch_async(dispatch_get_main_queue(), ^{
                [self.delegate airPlayServerDidStopHLSPlayback];
            });
        }
    }
}

- (void)handleVideoPlayLocation:(nullable NSString *)location startPosition:(float)startPosition {
    NSLog(@"[AirCast] AirPlay video play location=%@ start=%.3f", location, startPosition);
    if (location.length == 0) return;

    NSURL *url = [NSURL URLWithString:location];
    if (!url || url.scheme.length == 0) {
        NSLog(@"[AirCast] invalid AirPlay video URL: %@", location);
        return;
    }

    dispatch_async(dispatch_get_main_queue(), ^{
        // Silent cleanup only: never fire the "stop" delegate here. A queued
        // stop delegate was removing the layer we add a few lines below.
        [self _cleanupHLSPlayer];

        AVPlayerItem *item = [AVPlayerItem playerItemWithURL:url];
        // Cap forward buffer to ~1s so the receiver does not add several extra
        // seconds on top of the sender's HLS segment delay (the dominant part).
        // A small buffer trades a little robustness for lower latency; never 0.
        if (@available(iOS 10.0, *)) {
            item.preferredForwardBufferDuration = 1.0;
        }
        AVPlayer *player = [AVPlayer playerWithPlayerItem:item];
        // Start as soon as a frame is ready instead of waiting to fill the buffer.
        if (@available(iOS 10.0, *)) {
            player.automaticallyWaitsToMinimizeStalling = NO;
        }
        // OpminiScreen already outputs a remote HLS stream. Do not route it back out via AirPlay.
        player.allowsExternalPlayback = NO;
        player.muted = !self.audioEnabled;

        AVPlayerLayer *layer = [AVPlayerLayer playerLayerWithPlayer:player];
        layer.frame = [UIScreen mainScreen].bounds;
        layer.videoGravity = AVLayerVideoGravityResizeAspect;
        layer.backgroundColor = [UIColor blackColor].CGColor;

        self.hlsPlayer = player;
        self.hlsPlayerLayer = layer;

        if ([self.delegate respondsToSelector:@selector(airPlayServerDidStartHLSPlaybackWithPlayerLayer:)]) {
            [self.delegate airPlayServerDidStartHLSPlaybackWithPlayerLayer:layer];
        }

        if (startPosition > 0.01) {
            [player seekToTime:CMTimeMakeWithSeconds(startPosition, 600)];
        }
        [player play];

        self.state = AirPlayServerStateConnectedMirroring;
        NSLog(@"[AirCast] HLS playback started: %@", url.absoluteString);
    });
}

#pragma mark - iOSVideoRendererDelegate

- (void)videoRendererDidUpdateDimensions:(CGSize)size {
    if ([_delegate respondsToSelector:@selector(airPlayServerDidUpdateResolution:)]) {
        [_delegate airPlayServerDidUpdateResolution:size];
    }
}

- (void)videoRendererDidUpdateFPS:(double)fps {
    if ([_delegate respondsToSelector:@selector(airPlayServerDidUpdateBitrate:fps:)]) {
        [_delegate airPlayServerDidUpdateBitrate:0 fps:fps];
    }
}

- (void)videoRendererDidReceiveFirstFrame {
    self.state = AirPlayServerStateConnectedMirroring;
}

#pragma mark - iOSAudioRendererDelegate

- (void)audioRendererDidStartPlaying {
    if (self.state != AirPlayServerStateConnectedMirroring) {
        self.state = AirPlayServerStateConnectedAudioOnly;
    }
}

- (void)audioRendererDidStopPlaying {
    if (self.state == AirPlayServerStateConnectedAudioOnly) {
        self.state = AirPlayServerStateAdvertising;
    }
}

- (void)audioRendererDidChangeVolume:(float)volume {
}

#pragma mark - NSNetServiceBrowserDelegate (Permission Trigger Only)

- (void)netServiceBrowser:(NSNetServiceBrowser *)browser didFindService:(NSNetService *)service moreComing:(BOOL)moreComing {
}

@end

#pragma mark - C Callback Implementations

static void cb_conn_init(void *cls) {
    AirPlayServerManager *mgr = (__bridge AirPlayServerManager *)cls;
    [mgr handleConnInit];
}

static void cb_conn_destroy(void *cls) {
    AirPlayServerManager *mgr = (__bridge AirPlayServerManager *)cls;
    [mgr handleConnDestroy];
}

static void cb_conn_reset(void *cls, int reason) {
    AirPlayServerManager *mgr = (__bridge AirPlayServerManager *)cls;
    [mgr handleConnDestroy];
}

static void cb_conn_feedback(void *cls) {
}

static void cb_audio_process(void *cls, raop_ntp_t *ntp, audio_decode_struct *data) {
    AirPlayServerManager *mgr = (__bridge AirPlayServerManager *)cls;
    // 仅画面模式：丢弃音频包，不送渲染器
    if (!mgr.audioEnabled) return;
    if (mgr.audioRenderer && data && data->data_len > 0) {
        [mgr.audioRenderer processAudioPacket:data->data length:data->data_len rtpTime:data->rtp_time];
    }
}

static void cb_video_process(void *cls, raop_ntp_t *ntp, video_decode_struct *data) {
    AirPlayServerManager *mgr = (__bridge AirPlayServerManager *)cls;
    if (mgr.videoRenderer && data && data->data_len > 0) {
        uint64_t ts = data->ntp_time_remote ? data->ntp_time_remote : data->ntp_time_local;
        [mgr.videoRenderer processNALUData:data->data length:data->data_len ntpTime:ts hasMoreFrames:data->has_more_frames];
    }
}

static void cb_video_pause(void *cls) {
}

static void cb_video_resume(void *cls) {
}

static void cb_video_reset(void *cls, reset_type_t reset_type) {
    AirPlayServerManager *mgr = (__bridge AirPlayServerManager *)cls;
    [mgr.videoRenderer reset];
}

static void cb_audio_flush(void *cls) {
    AirPlayServerManager *mgr = (__bridge AirPlayServerManager *)cls;
    [mgr.audioRenderer flush];
}

static void cb_video_flush(void *cls) {
    AirPlayServerManager *mgr = (__bridge AirPlayServerManager *)cls;
    [mgr.videoRenderer flush];
}

static double cb_audio_set_client_volume(void *cls) {
    AirPlayServerManager *mgr = (__bridge AirPlayServerManager *)cls;
    return (double)mgr.audioRenderer.volume;
}

static void cb_audio_set_volume(void *cls, float volume) {
    AirPlayServerManager *mgr = (__bridge AirPlayServerManager *)cls;
    float linearVol = 1.0f;
    if (volume <= -144.0f) {
        linearVol = 0.0f;
    } else if (volume <= -30.0f) {
        linearVol = 0.0f;
    } else if (volume >= 0.0f) {
        linearVol = 1.0f;
    } else {
        linearVol = (volume + 30.0f) / 30.0f;
    }
    [mgr.audioRenderer setVolume:linearVol];
}

static void cb_audio_set_metadata(void *cls, const void *buffer, int buflen) {
    AirPlayServerManager *mgr = (__bridge AirPlayServerManager *)cls;
    [mgr handleAudioMetadata:buffer length:buflen];
}

static void cb_audio_set_coverart(void *cls, const void *buffer, int buflen) {
    AirPlayServerManager *mgr = (__bridge AirPlayServerManager *)cls;
    if (buffer && buflen > 0) {
        NSData *imageData = [NSData dataWithBytes:buffer length:buflen];
        UIImage *img = [UIImage imageWithData:imageData];
        if (img) {
            [mgr handleAudioCoverart:img];
        }
    }
}

static void cb_audio_stop_coverart_rendering(void *cls) {
}

static void cb_audio_remote_control_id(void *cls, const char *dacp_id, const char *active_remote_header) {
}

static void cb_audio_set_progress(void *cls, uint32_t *start, uint32_t *curr, uint32_t *end) {
}

static void cb_audio_get_format(void *cls, unsigned char *ct, unsigned short *spf, bool *usingScreen, bool *isMedia, uint64_t *audioFormat) {
    AirPlayServerManager *mgr = (__bridge AirPlayServerManager *)cls;
    unsigned char codecType = ct ? *ct : 4;
    NSLog(@"[AirPlay Audio] audio_get_format: ct=%d, spf=%d, usingScreen=%d, isMedia=%d, audioFormat=0x%llx",
          codecType, spf ? *spf : 0, usingScreen ? *usingScreen : 0, isMedia ? *isMedia : 0, audioFormat ? *audioFormat : 0);
    [mgr.audioRenderer setupWithCompressionType:codecType sampleRate:44100.0 channels:2];
}

static void cb_video_report_size(void *cls, float *width_source, float *height_source, float *width, float *height) {
    AirPlayServerManager *mgr = (__bridge AirPlayServerManager *)cls;
    if (width && height) {
        CGSize res = CGSizeMake(*width, *height);
        dispatch_async(dispatch_get_main_queue(), ^{
            [mgr videoRendererDidUpdateDimensions:res];
        });
    }
}

static void cb_mirror_video_running(void *cls, bool is_running) {
    if (is_running) {
        dispatch_async(dispatch_get_main_queue(), ^{
            AirPlayServerManager *mgr = (__bridge AirPlayServerManager *)cls;
            mgr.state = AirPlayServerStateConnectedMirroring;
        });
    }
}

static void cb_report_client_request(void *cls, char *deviceid, char *model, char *name, bool *admit) {
    AirPlayServerManager *mgr = (__bridge AirPlayServerManager *)cls;
    NSString *cName = name ? [NSString stringWithUTF8String:name] : @"Apple Device";
    NSString *cModel = model ? [NSString stringWithUTF8String:model] : @"Apple TV";
    NSString *cDevId = deviceid ? [NSString stringWithUTF8String:deviceid] : @"";
    
    [mgr handleClientRequestWithName:cName model:cModel deviceId:cDevId];
    if (admit) *admit = true;
}

static void cb_display_pin(void *cls, char *pin) {
}

static void cb_register_client(void *cls, const char *device_id, const char *pk_str, const char *name) {
}

static bool cb_check_register(void *cls, const char *pk_str) {
    return true;
}

static const char* cb_passwd(void *cls, int *len) {
    if (len) *len = 0;
    return NULL;
}

static void cb_export_dacp(void *cls, const char *active_remote, const char *dacp_id) {
}

static int cb_video_set_codec(void *cls, video_codec_t codec) {
    return 0;
}

static void cb_on_video_play(void *cls, const char *location, const float start_position) {
    AirPlayServerManager *mgr = (__bridge AirPlayServerManager *)cls;
    [mgr handleVideoPlayLocation:location ? [NSString stringWithUTF8String:location] : nil startPosition:start_position];
}

static void cb_on_video_scrub(void *cls, const float position) {
}

static void cb_on_video_rate(void *cls, const float rate) {
}

static void cb_on_video_stop(void *cls) {
    AirPlayServerManager *mgr = (__bridge AirPlayServerManager *)cls;
    // HLS video is rendered by a local AVPlayer pulling the HTTP stream; the
    // RTSP "POST /stop" from iOS is session housekeeping and does NOT mean the
    // AVPlayer has finished. OpminiScreen sends it mid-playback, which used to
    // tear down a perfectly healthy picture a few seconds after it appeared.
    // Only tear down when the player is genuinely gone or has failed.
    AVPlayer *player = mgr.hlsPlayer;
    BOOL stillRendering = (player != nil && player.currentItem != nil &&
                           player.currentItem.status != AVPlayerItemStatusFailed);
    if (stillRendering) {
        NSLog(@"[AirCast] on_video_stop ignored (HLS still rendering)");
        return;
    }
    NSLog(@"[AirCast] on_video_stop -> stopHLSPlayback");
    [mgr stopHLSPlayback];
}

static void cb_on_video_acquire_playback_info(void *cls, playback_info_t *playback_video) {
    if (!playback_video) return;
    AirPlayServerManager *mgr = (__bridge AirPlayServerManager *)cls;
    AVPlayer *player = mgr.hlsPlayer;
    // Once a /play has been received and an HLS player exists, keep reporting a
    // healthy playing state. Do NOT require currentItem.status == ReadyToPlay:
    // HLS buffers intermittently (status flips to Unknown during segment loads),
    // and a single -1 reply makes the C layer treat the stream as finished and
    // disconnect/reset -> the picture vanishes a few seconds after appearing.
    // Only report idle BEFORE any /play, to invite the initial /play request.
    BOOL playing = (player != nil && player.currentItem != nil);
    if (!playing) {
        playback_video->duration = -1.0;
        playback_video->position = -1.0;
        playback_video->rate = 0.0f;
        playback_video->ready_to_play = true;
        return;
    }
    playback_video->ready_to_play = true;
    playback_video->playback_likely_to_keep_up = true;
    playback_video->rate = 1.0f;
    playback_video->position = 0.0;
    playback_video->duration = 1000.0;
}

static float cb_on_video_playlist_remove(void *cls) {
    return 0.0f;
}

static void cb_get_custom_profile(void *cls, const char **custom_profile) {
    if (custom_profile) *custom_profile = NULL;
}
