// SLKSAudioWriter —— 快手语音文件写回器
// CN-TaylorChen | github.com/CN-TaylorChen

#import "SLKSAudioWriter.h"
#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>

static const UInt32 kSLKSRate = 16000;
static const UInt32 kSLKSChannels = 1;
static const UInt32 kSLKSBitrate = 48000;

typedef struct {
    const UInt8 *pcm;
    UInt32 totalFrames;
    UInt32 pos;
} SLKSFeed;

static AudioStreamBasicDescription SLPCM16kDesc(void) {
    AudioStreamBasicDescription d;
    memset(&d, 0, sizeof(d));
    d.mSampleRate = kSLKSRate;
    d.mFormatID = kAudioFormatLinearPCM;
    d.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked;
    d.mChannelsPerFrame = kSLKSChannels;
    d.mBitsPerChannel = 16;
    d.mBytesPerFrame = 2 * kSLKSChannels;
    d.mBytesPerPacket = 2 * kSLKSChannels;
    d.mFramesPerPacket = 1;
    return d;
}

// 把 PCM 喂给 AudioConverter
static OSStatus SLKSFeedProc(AudioConverterRef conv,
                             UInt32 *ioPackets,
                             AudioBufferList *ioData,
                             AudioStreamPacketDescription **outDesc,
                             void *userData) {
    SLKSFeed *s = (SLKSFeed *)userData;
    if (!s || s->pos >= s->totalFrames) { *ioPackets = 0; return noErr; }
    UInt32 want = *ioPackets;
    UInt32 avail = s->totalFrames - s->pos;
    UInt32 give = want < avail ? want : avail;
    ioData->mNumberBuffers = 1;
    ioData->mBuffers[0].mNumberChannels = kSLKSChannels;
    ioData->mBuffers[0].mDataByteSize = give * 2;
    ioData->mBuffers[0].mData = (void *)(s->pcm + s->pos * 2);
    s->pos += give;
    *ioPackets = give;
    if (outDesc) *outDesc = NULL;
    return noErr;
}

// ADTS 头：MPEG-4 / AAC-LC / 16kHz / mono
static void SLKSAppendADTSHeader(NSMutableData *out, UInt32 payloadLen) {
    UInt32 frameLen = payloadLen + 7;
    UInt8 h[7];
    h[0] = 0xFF;
    h[1] = 0xF1;                                        // MPEG-4, layer 00, 无 CRC
    h[2] = (UInt8)(((2 - 1) << 6) | (8 << 2) | ((kSLKSChannels >> 2) & 0x01)); // profile=LC, sfIdx=8(16000)
    h[3] = (UInt8)(((kSLKSChannels & 0x03) << 6) | ((frameLen >> 11) & 0x03));
    h[4] = (UInt8)((frameLen >> 3) & 0xFF);
    h[5] = (UInt8)(((frameLen & 0x07) << 5) | 0x1F);
    h[6] = 0xFC;
    [out appendBytes:h length:7];
}

@implementation SLKSAudioWriter

+ (BOOL)isADTSData:(NSData *)head {
    if (head.length < 2) return NO;
    const UInt8 *b = head.bytes;
    return (b[0] == 0xFF && (b[1] & 0xF0) == 0xF0);
}

+ (BOOL)isADTSFileAtPath:(NSString *)path {
    NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!fh) return NO;
    NSData *head = [fh readDataOfLength:2];
    @try { [fh closeFile]; } @catch (NSException *e) {}
    return [self isADTSData:head];
}

#pragma mark - 解码成 16k 单声道 PCM

+ (NSData *)pcm16kMonoFromFile:(NSString *)srcPath message:(NSString **)msg {
    ExtAudioFileRef in = NULL;
    OSStatus st = ExtAudioFileOpenURL((__bridge CFURLRef)[NSURL fileURLWithPath:srcPath], &in);
    if (st != noErr || !in) {
        if (msg) *msg = [NSString stringWithFormat:@"open=%d", (int)st];
        return nil;
    }
    AudioStreamBasicDescription client = SLPCM16kDesc();
    st = ExtAudioFileSetProperty(in, kExtAudioFileProperty_ClientDataFormat, sizeof(client), &client);
    if (st != noErr) {
        ExtAudioFileDispose(in);
        if (msg) *msg = [NSString stringWithFormat:@"setfmt=%d", (int)st];
        return nil;
    }
    NSMutableData *out = [NSMutableData data];
    UInt32 chunk = 4096;
    UInt16 *buf = (UInt16 *)malloc(chunk * 2);
    if (!buf) { ExtAudioFileDispose(in); if (msg) *msg = @"malloc"; return nil; }
    while (1) {
        AudioBufferList abl;
        abl.mNumberBuffers = 1;
        abl.mBuffers[0].mNumberChannels = kSLKSChannels;
        abl.mBuffers[0].mDataByteSize = chunk * 2;
        abl.mBuffers[0].mData = buf;
        UInt32 frames = chunk;
        st = ExtAudioFileRead(in, &frames, &abl);
        if (st != noErr || frames == 0) break;
        [out appendBytes:buf length:frames * 2];
    }
    free(buf);
    ExtAudioFileDispose(in);
    if (!out.length) { if (msg) *msg = @"empty"; return nil; }
    return out;
}

#pragma mark - 编码 ADTS

+ (NSData *)adtsDataFromPCM:(NSData *)pcm message:(NSString **)msg {
    AudioStreamBasicDescription inDesc = SLPCM16kDesc();
    AudioStreamBasicDescription outDesc;
    memset(&outDesc, 0, sizeof(outDesc));
    outDesc.mFormatID = kAudioFormatMPEG4AAC;
    outDesc.mSampleRate = kSLKSRate;
    outDesc.mChannelsPerFrame = kSLKSChannels;
    outDesc.mFramesPerPacket = 1024;

    AudioConverterRef conv = NULL;
    OSStatus st = AudioConverterNew(&inDesc, &outDesc, &conv);
    if (st != noErr || !conv) {
        if (msg) *msg = [NSString stringWithFormat:@"convnew=%d", (int)st];
        return nil;
    }
    UInt32 bitrate = kSLKSBitrate;
    AudioConverterSetProperty(conv, kAudioConverterEncodeBitRate, sizeof(bitrate), &bitrate);
    UInt32 quality = 64;
    AudioConverterSetProperty(conv, kAudioConverterCodecQuality, sizeof(quality), &quality);

    SLKSFeed feed;
    feed.pcm = (const UInt8 *)pcm.bytes;
    feed.totalFrames = (UInt32)(pcm.length / 2);
    feed.pos = 0;

    const UInt32 maxPackets = 32;
    const UInt32 bufSize = 1024 * maxPackets;
    NSMutableData *out = [NSMutableData data];
    AudioStreamPacketDescription *descs =
        (AudioStreamPacketDescription *)malloc(sizeof(AudioStreamPacketDescription) * maxPackets);
    UInt8 *outBuf = (UInt8 *)malloc(bufSize);
    if (!descs || !outBuf) {
        if (descs) free(descs);
        if (outBuf) free(outBuf);
        AudioConverterDispose(conv);
        if (msg) *msg = @"malloc";
        return nil;
    }
    while (1) {
        AudioBufferList abl;
        abl.mNumberBuffers = 1;
        abl.mBuffers[0].mNumberChannels = kSLKSChannels;
        abl.mBuffers[0].mDataByteSize = bufSize;
        abl.mBuffers[0].mData = outBuf;
        UInt32 packets = maxPackets;
        st = AudioConverterFillComplexBuffer(conv, SLKSFeedProc, &feed, &packets, &abl, descs);
        if (packets == 0) break;
        for (UInt32 i = 0; i < packets; i++) {
            UInt32 off = descs[i].mStartOffset >= 0 ? (UInt32)descs[i].mStartOffset : 0;
            UInt32 len = descs[i].mDataByteSize;
            if (!len || off + len > bufSize) continue;
            SLKSAppendADTSHeader(out, len);
            [out appendBytes:(outBuf + off) length:len];
        }
        // 输入读尽后 FillComplexBuffer 常带一个非 0 状态返回，但 packets 已填好，收尾即可
        if (st != noErr) break;
    }
    free(descs);
    free(outBuf);
    AudioConverterDispose(conv);
    if (out.length <= 7) { if (msg) *msg = @"no-packet"; return nil; }
    return out;
}

+ (NSData *)adtsDataFromFile:(NSString *)srcPath duration:(double *)durOut {
    if (!srcPath.length || ![[NSFileManager defaultManager] fileExistsAtPath:srcPath]) return nil;
    NSString *msg = nil;
    NSData *pcm = [self pcm16kMonoFromFile:srcPath message:&msg];
    if (!pcm.length) {
        NSLog(@"SLKS-WRITER: decode fail %@ (%@)", srcPath.lastPathComponent, msg ?: @"?");
        return nil;
    }
    NSData *adts = [self adtsDataFromPCM:pcm message:&msg];
    if (!adts.length) {
        NSLog(@"SLKS-WRITER: encode fail (%@)", msg ?: @"?");
        return nil;
    }
    double dur = [self durationOfADTSData:adts];
    if (durOut) *durOut = dur;
    NSLog(@"SLKS-WRITER: %@ -> adts %lu bytes %.2fs",
          srcPath.lastPathComponent, (unsigned long)adts.length, dur);
    return adts;
}

+ (double)durationOfADTSData:(NSData *)data {
    const UInt8 *p = (const UInt8 *)data.bytes;
    NSUInteger n = data.length;
    NSUInteger i = 0;
    UInt32 frames = 0;
    while (i + 7 <= n) {
        if (!(p[i] == 0xFF && (p[i + 1] & 0xF0) == 0xF0)) { i++; continue; }
        UInt32 len = ((UInt32)(p[i + 3] & 0x03) << 11) | ((UInt32)p[i + 4] << 3) | ((UInt32)p[i + 5] >> 5);
        if (len < 7) break;
        frames += 1024;
        i += len;
    }
    return frames ? (double)frames / (double)kSLKSRate : 0;
}

#pragma mark - 写回

+ (BOOL)overwritePath:(NSString *)targetPath withData:(NSData *)data {
    if (!targetPath.length || !data.length) return NO;
    BOOL ok = [data writeToFile:targetPath atomically:NO];
    if (!ok) {
        [[NSFileManager defaultManager] createDirectoryAtPath:[targetPath stringByDeletingLastPathComponent]
                                  withIntermediateDirectories:YES attributes:nil error:nil];
        ok = [data writeToFile:targetPath atomically:NO];
    }
    return ok;
}

+ (BOOL)writeAudioFile:(NSString *)srcPath
                toPath:(NSString *)targetPath
              duration:(double *)durOut
                 bytes:(NSUInteger *)lenOut {
    if (durOut) *durOut = 0;
    if (lenOut) *lenOut = 0;
    if (!srcPath.length || !targetPath.length) return NO;
    if (![[NSFileManager defaultManager] fileExistsAtPath:srcPath]) return NO;

    BOOL targetADTS = [self isADTSFileAtPath:targetPath]
        || [targetPath.pathExtension.lowercaseString isEqualToString:@"aac"];

    NSData *payload = nil;
    double dur = 0;
    if (targetADTS) {
        payload = [self adtsDataFromFile:srcPath duration:&dur];
        if (payload.length <= 7) {
            NSLog(@"SLKS-WRITER: ADTS 转码失败，回退原始字节（快手可能判为坏文件）");
            payload = nil;
            dur = 0;
        }
    }
    if (!payload) {
        payload = [NSData dataWithContentsOfFile:srcPath];
        if (!payload.length) return NO;
        // 目标本身就是 m4a/mp3 时原样写；若目标其实是别的容器，这里由快手自行嗅探
        if (targetADTS) dur = 0;
    }
    BOOL ok = [self overwritePath:targetPath withData:payload];
    if (lenOut) *lenOut = payload.length;
    if (durOut) *durOut = dur;
    return ok;
}

@end
