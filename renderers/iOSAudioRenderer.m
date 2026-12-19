#import "iOSAudioRenderer.h"
#import <AudioToolbox/AudioToolbox.h>
#import <AVFoundation/AVFoundation.h>

#define NUM_BUFFERS 32
#define AUDIO_PCM_BUFFER_SIZE 4096
#define PREBUFFER_COUNT 4

typedef struct {
    const uint8_t *data;
    size_t length;
    BOOL packetProvided;
    AudioStreamPacketDescription packetDesc;
} ConverterInputContext;

static OSStatus ConverterInputDataProc(AudioConverterRef inAudioConverter,
                                       UInt32 *ioNumberDataPackets,
                                       AudioBufferList *ioData,
                                       AudioStreamPacketDescription **outDataPacketDescription,
                                       void *inUserData) {
    ConverterInputContext *ctx = (ConverterInputContext *)inUserData;
    if (ctx->packetProvided || ctx->length == 0) {
        *ioNumberDataPackets = 0;
        return noErr;
    }
    
    ioData->mNumberBuffers = 1;
    ioData->mBuffers[0].mNumberChannels = 2;
    ioData->mBuffers[0].mDataByteSize = (UInt32)ctx->length;
    ioData->mBuffers[0].mData = (void *)ctx->data;
    
    ctx->packetDesc.mStartOffset = 0;
    ctx->packetDesc.mVariableFramesInPacket = 0;
    ctx->packetDesc.mDataByteSize = (UInt32)ctx->length;
    if (outDataPacketDescription) {
        *outDataPacketDescription = &ctx->packetDesc;
    }
    
    *ioNumberDataPackets = 1;
    ctx->packetProvided = YES;
    return noErr;
}

@interface iOSAudioRenderer () {
    AudioQueueRef _audioQueue;
    AudioQueueBufferRef _audioBuffers[NUM_BUFFERS];
    BOOL _bufferInUse[NUM_BUFFERS];
    
    AudioConverterRef _audioConverter;
    AudioStreamBasicDescription _asbdOutput;
    
    UInt8 _currentCompressionType;
    Float64 _currentSampleRate;
    UInt32 _currentChannels;
    
    BOOL _isPlaying;
    NSUInteger _enqueuedBufferCount;
    float _volume;
}
- (void)handleBufferFinished:(AudioQueueBufferRef)buffer;
@end

static void AQOutputCallback(void *inUserData, AudioQueueRef inAQ, AudioQueueBufferRef inBuffer) {
    iOSAudioRenderer *renderer = (__bridge iOSAudioRenderer *)inUserData;
    [renderer handleBufferFinished:inBuffer];
}

@implementation iOSAudioRenderer

- (instancetype)init {
    self = [super init];
    if (self) {
        _audioQueue = NULL;
        _audioConverter = NULL;
        _isPlaying = NO;
        _enqueuedBufferCount = 0;
        _volume = 1.0f;
        _currentCompressionType = 0;
        _currentSampleRate = 44100.0;
        _currentChannels = 2;
        
        [self _setupAudioSession];
    }
    return self;
}

- (void)dealloc {
    [self stop];
}

- (void)_setupAudioSession {
    NSError *error = nil;
    AVAudioSession *session = [AVAudioSession sharedInstance];
    
    AVAudioSessionCategoryOptions options = AVAudioSessionCategoryOptionAllowBluetooth | AVAudioSessionCategoryOptionAllowBluetoothA2DP;
    [session setCategory:AVAudioSessionCategoryPlayback
             withOptions:options
                   error:&error];
    if (error) {
        NSLog(@"[AirCast Audio] setCategory error: %@", error);
        error = nil;
    }
    
    [session setMode:AVAudioSessionModeDefault error:&error];
    [session setActive:YES error:&error];
    if (error) {
        NSLog(@"[AirCast Audio] setActive error: %@", error);
    }
}

- (void)setupWithCompressionType:(UInt8)ct sampleRate:(Float64)sampleRate channels:(UInt32)channels {
    @synchronized (self) {
        if (_audioQueue && _currentCompressionType == ct && 
            _currentSampleRate == sampleRate && _currentChannels == channels) {
            return;
        }
        
        [self _teardownAudioQueue_locked];
        [self _setupAudioSession];
        
        _currentCompressionType = ct;
        _currentSampleRate = (sampleRate > 0) ? sampleRate : 44100.0;
        _currentChannels = (channels > 0) ? channels : 2;
        _enqueuedBufferCount = 0;
        
        // Output format: Linear PCM (44.1kHz, 16-bit stereo)
        memset(&_asbdOutput, 0, sizeof(AudioStreamBasicDescription));
        _asbdOutput.mSampleRate = _currentSampleRate;
        _asbdOutput.mFormatID = kAudioFormatLinearPCM;
        _asbdOutput.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked;
        _asbdOutput.mBitsPerChannel = 16;
        _asbdOutput.mChannelsPerFrame = _currentChannels;
        _asbdOutput.mBytesPerFrame = 2 * _currentChannels;
        _asbdOutput.mFramesPerPacket = 1;
        _asbdOutput.mBytesPerPacket = _asbdOutput.mBytesPerFrame;
        
        // Setup AudioConverter for compressed formats (AAC-ELD or ALAC)
        if (ct != 1) {
            AudioStreamBasicDescription asbdInput;
            memset(&asbdInput, 0, sizeof(AudioStreamBasicDescription));
            asbdInput.mSampleRate = _currentSampleRate;
            asbdInput.mChannelsPerFrame = _currentChannels;
            
            if (ct == 2) {
                asbdInput.mFormatID = kAudioFormatAppleLossless;
                asbdInput.mFramesPerPacket = 352;
            } else {
                asbdInput.mFormatID = kAudioFormatMPEG4AAC_ELD;
                asbdInput.mFramesPerPacket = 480;
            }
            
            OSStatus convStatus = AudioConverterNew(&asbdInput, &_asbdOutput, &_audioConverter);
            if (convStatus == noErr && _audioConverter) {
                if (ct == 2) {
                    const UInt8 alacCookie[36] = {
                        0x00, 0x00, 0x00, 0x24, 0x61, 0x6c, 0x61, 0x63,
                        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x60,
                        0x00, 0x10, 0x28, 0x0a, 0x0e, 0x02, 0x00, 0xff,
                        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
                        0x00, 0x00, 0xac, 0x44
                    };
                    AudioConverterSetProperty(_audioConverter, kAudioConverterDecompressionMagicCookie, sizeof(alacCookie), alacCookie);
                } else {
                    const UInt8 aacEldCookie[4] = { 0xF8, 0xE8, 0x50, 0x00 };
                    AudioConverterSetProperty(_audioConverter, kAudioConverterDecompressionMagicCookie, sizeof(aacEldCookie), aacEldCookie);
                }
            } else {
                NSLog(@"[AirCast Audio] AudioConverterNew failed: %d", (int)convStatus);
            }
        }
        
        OSStatus status = AudioQueueNewOutput(
            &_asbdOutput,
            AQOutputCallback,
            (__bridge void *)self,
            NULL,
            NULL,
            0,
            &_audioQueue
        );
        
        if (status != noErr || !_audioQueue) {
            NSLog(@"[AirCast Audio] Failed to create AudioQueue: %d", (int)status);
            return;
        }
        
        for (int i = 0; i < NUM_BUFFERS; i++) {
            AudioQueueAllocateBuffer(_audioQueue, AUDIO_PCM_BUFFER_SIZE, &_audioBuffers[i]);
            _bufferInUse[i] = NO;
        }
        
        AudioQueueSetParameter(_audioQueue, kAudioQueueParam_Volume, _volume);
        _isPlaying = NO;
    }
}

- (void)handleBufferFinished:(AudioQueueBufferRef)buffer {
    @synchronized (self) {
        for (int i = 0; i < NUM_BUFFERS; i++) {
            if (_audioBuffers[i] == buffer) {
                _bufferInUse[i] = NO;
                break;
            }
        }
    }
}

- (void)processAudioPacket:(const uint8_t *)data length:(size_t)length rtpTime:(uint32_t)rtpTime {
    if (!data || length == 0) return;
    
    @synchronized (self) {
        if (!_audioQueue) {
            [self setupWithCompressionType:8 sampleRate:44100.0 channels:2];
        }
        if (!_audioQueue) return;
        
        if (_currentCompressionType != 1 && !_audioConverter) {
            return;
        }
        
        const uint8_t *pcmData = data;
        UInt32 pcmBytes = (UInt32)length;
        uint8_t decodedBuffer[AUDIO_PCM_BUFFER_SIZE];
        
        if (_audioConverter) {
            ConverterInputContext ctx;
            ctx.data = data;
            ctx.length = length;
            ctx.packetProvided = NO;
            
            UInt32 framesToDecode = (_currentCompressionType == 2) ? 352 : 480;
            UInt32 ioOutputDataPacketSize = framesToDecode;
            AudioBufferList outBufferList;
            outBufferList.mNumberBuffers = 1;
            outBufferList.mBuffers[0].mNumberChannels = _currentChannels;
            outBufferList.mBuffers[0].mDataByteSize = sizeof(decodedBuffer);
            outBufferList.mBuffers[0].mData = decodedBuffer;
            
            OSStatus status = AudioConverterFillComplexBuffer(_audioConverter,
                                                              ConverterInputDataProc,
                                                              &ctx,
                                                              &ioOutputDataPacketSize,
                                                              &outBufferList,
                                                              NULL);
            if (status != noErr || outBufferList.mBuffers[0].mDataByteSize == 0) {
                return;
            }
            pcmData = decodedBuffer;
            pcmBytes = outBufferList.mBuffers[0].mDataByteSize;
        }
        
        // Find available buffer
        int freeIndex = -1;
        for (int i = 0; i < NUM_BUFFERS; i++) {
            if (!_bufferInUse[i]) {
                freeIndex = i;
                break;
            }
        }
        
        if (freeIndex < 0) {
            // Buffer pool fully saturated; drop current frame to avoid corrupting playing buffer
            return;
        }
        
        AudioQueueBufferRef buf = _audioBuffers[freeIndex];
        if (!buf) return;
        
        UInt32 copyLen = (pcmBytes > AUDIO_PCM_BUFFER_SIZE) ? AUDIO_PCM_BUFFER_SIZE : pcmBytes;
        memcpy(buf->mAudioData, pcmData, copyLen);
        buf->mAudioDataByteSize = copyLen;
        _bufferInUse[freeIndex] = YES;
        
        OSStatus status = AudioQueueEnqueueBuffer(_audioQueue, buf, 0, NULL);
        if (status != noErr) {
            _bufferInUse[freeIndex] = NO;
            return;
        }
        
        _enqueuedBufferCount++;
        if (!_isPlaying && _enqueuedBufferCount >= PREBUFFER_COUNT) {
            AudioQueueStart(_audioQueue, NULL);
            _isPlaying = YES;
            dispatch_async(dispatch_get_main_queue(), ^{
                if ([self->_delegate respondsToSelector:@selector(audioRendererDidStartPlaying)]) {
                    [self->_delegate audioRendererDidStartPlaying];
                }
            });
        }
    }
}

- (void)setVolume:(float)volume {
    @synchronized (self) {
        _volume = fmaxf(0.0f, fminf(1.0f, volume));
        if (_audioQueue) {
            AudioQueueSetParameter(_audioQueue, kAudioQueueParam_Volume, _volume);
        }
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([self->_delegate respondsToSelector:@selector(audioRendererDidChangeVolume:)]) {
            [self->_delegate audioRendererDidChangeVolume:self->_volume];
        }
    });
}

- (float)volume {
    @synchronized (self) {
        return _volume;
    }
}

- (BOOL)isPlaying {
    @synchronized (self) {
        return _isPlaying;
    }
}

- (void)flush {
    @synchronized (self) {
        if (_audioQueue) {
            AudioQueueFlush(_audioQueue);
            AudioQueueReset(_audioQueue);
            for (int i = 0; i < NUM_BUFFERS; i++) {
                _bufferInUse[i] = NO;
            }
        }
        if (_audioConverter) {
            AudioConverterReset(_audioConverter);
        }
        _isPlaying = NO;
        _enqueuedBufferCount = 0;
    }
}

- (void)start {
    @synchronized (self) {
        if (_audioQueue && !_isPlaying) {
            AudioQueueStart(_audioQueue, NULL);
            _isPlaying = YES;
        }
    }
}

- (void)stop {
    @synchronized (self) {
        [self _teardownAudioQueue_locked];
    }
}

- (void)_teardownAudioQueue_locked {
    if (_audioQueue) {
        AudioQueueStop(_audioQueue, YES);
        for (int i = 0; i < NUM_BUFFERS; i++) {
            if (_audioBuffers[i]) {
                AudioQueueFreeBuffer(_audioQueue, _audioBuffers[i]);
                _audioBuffers[i] = NULL;
                _bufferInUse[i] = NO;
            }
        }
        AudioQueueDispose(_audioQueue, YES);
        _audioQueue = NULL;
        _isPlaying = NO;
        _enqueuedBufferCount = 0;
    }
    if (_audioConverter) {
        AudioConverterDispose(_audioConverter);
        _audioConverter = NULL;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([self->_delegate respondsToSelector:@selector(audioRendererDidStopPlaying)]) {
            [self->_delegate audioRendererDidStopPlaying];
        }
    });
}

@end
