// SLKSAudioWriter —— 快手语音文件写回器
// CN-TaylorChen | github.com/CN-TaylorChen
//
// 快手（KMP 录音器）落盘的是 ADTS 裸流 .aac，声临合成的是 m4a（MP4 容器）。
// 把 m4a 字节塞进 .aac 路径，快手解不出帧 —— 「replace ok 但发出去还是原声」；
// 手搓 ADTS 头又容易写坏 —— 「点开就显示出错了，听不了」。
//
// v0.1.6 改走 AudioToolbox 的 AudioFile(kAudioFileAAC_ADTSType)：ADTS 头交给系统拼，
// 我们只做 解码 → 重采样 → AAC 编码 → 把包丢给 AudioFile。
// 写完必用系统解码器回验一遍，验不过就不动原文件（宁可发原声，也不发打不开的文件）。

#import "SLKSAudioWriter.h"
#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import "SLLog.h"

typedef struct {
    const UInt8 *pcm;
    UInt32 totalFrames;
    UInt32 pos;
    UInt32 channels;   // v0.1.9：喂数据必须按真实声道算步长，不然双声道会被腰斩
} SLKSFeed;

typedef struct {
    double sampleRate;
    UInt32 channels;
    UInt32 profile;   // ADTS profile 字段（AAC-LC = 1）
    BOOL valid;
} SLKSParams;

static const double kSLKSRateTable[13] = {96000, 88200, 64000, 48000, 44100, 32000, 24000,
                                          22050, 16000, 12000, 11025, 8000, 7350};

static AudioStreamBasicDescription SLKSPCMDesc(double rate, UInt32 channels) {
    AudioStreamBasicDescription d;
    memset(&d, 0, sizeof(d));
    d.mSampleRate = rate;
    d.mFormatID = kAudioFormatLinearPCM;
    d.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked;
    d.mChannelsPerFrame = channels;
    d.mBitsPerChannel = 16;
    d.mBytesPerFrame = 2 * channels;
    d.mBytesPerPacket = 2 * channels;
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
    UInt32 ch = s->channels ? s->channels : 1;
    UInt32 bpf = 2 * ch;
    ioData->mNumberBuffers = 1;
    ioData->mBuffers[0].mNumberChannels = ch;
    ioData->mBuffers[0].mDataByteSize = give * bpf;
    ioData->mBuffers[0].mData = (void *)(s->pcm + s->pos * bpf);
    s->pos += give;
    *ioPackets = give;
    if (outDesc) *outDesc = NULL;
    return noErr;
}

@implementation SLKSAudioWriter

#pragma mark - 容器嗅探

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

+ (NSString *)headHexOfPath:(NSString *)path {
    NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!fh) return @"(nil)";
    NSData *head = [fh readDataOfLength:8];
    @try { [fh closeFile]; } @catch (NSException *e) {}
    NSMutableString *s = [NSMutableString string];
    const UInt8 *b = head.bytes;
    for (NSUInteger i = 0; i < head.length; i++) [s appendFormat:@"%02X", b[i]];
    return s.length ? s : @"(empty)";
}

// 从原文件 ADTS 头读采样率 / 声道 / profile，尽量用和快手一样的参数编码
+ (SLKSParams)paramsFromADTSAtPath:(NSString *)path {
    SLKSParams p;
    memset(&p, 0, sizeof(p));
    NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!fh) return p;
    NSData *head = [fh readDataOfLength:7];
    @try { [fh closeFile]; } @catch (NSException *e) {}
    if (head.length < 7) return p;
    const UInt8 *b = head.bytes;
    if (!(b[0] == 0xFF && (b[1] & 0xF0) == 0xF0)) return p;
    // ADTS 头位序（v0.1.8 修正）：byte2 = profile(2) | sf_index(4) | private(1) | chan 高位(1)
    // byte3 高 2 位 = chan 低 2 位。v0.1.7 按「profile|sf|chan」硬算，把 0x5E 读成 7350Hz，
    // AAC 编码器直接回 convnew 失败（日志里那条 7350 ch=1 就是它）。
    // 位 16..21 = profile(2) sf_index(4) private(1) chan高位(1)，
    // 所以 sf_index 是 byte2 的 bit5..bit2 —— 右移 2 位再取低 4 位（v0.1.8 第二轮修正：
    // 上一版写成 >>1，0x5E 会读成 15（保留值），照样拿不到真采样率）。
    int sfIdx = (b[2] >> 2) & 0x0F;
    int chan = ((b[2] & 0x01) << 2) | ((b[3] >> 6) & 0x03);
    int profile = (b[2] >> 6) & 0x03;
    if (sfIdx < 0 || sfIdx > 12) return p;
    if (chan <= 0 || chan > 2) chan = 2;
    if (profile <= 0 || profile > 2) profile = 1;
    p.sampleRate = kSLKSRateTable[sfIdx];
    p.channels = (UInt32)chan;
    p.profile = (UInt32)profile;
    p.valid = YES;
    return p;
}

#pragma mark - 解码成目标规格 PCM

+ (NSData *)pcmFromFile:(NSString *)srcPath
                    rate:(double)rate
                channels:(UInt32)channels
                 message:(NSString **)msg {
    ExtAudioFileRef in = NULL;
    OSStatus st = ExtAudioFileOpenURL((__bridge CFURLRef)[NSURL fileURLWithPath:srcPath], &in);
    if (st != noErr || !in) {
        if (msg) *msg = [NSString stringWithFormat:@"open=%d", (int)st];
        return nil;
    }
    AudioStreamBasicDescription client = SLKSPCMDesc(rate, channels);
    st = ExtAudioFileSetProperty(in, kExtAudioFileProperty_ClientDataFormat, sizeof(client), &client);
    if (st != noErr) {
        ExtAudioFileDispose(in);
        if (msg) *msg = [NSString stringWithFormat:@"setfmt=%d", (int)st];
        return nil;
    }
    NSMutableData *out = [NSMutableData data];
    UInt32 chunk = 4096;
    UInt16 *buf = (UInt16 *)malloc(chunk * 2 * channels);
    if (!buf) { ExtAudioFileDispose(in); if (msg) *msg = @"malloc"; return nil; }
    while (1) {
        AudioBufferList abl;
        abl.mNumberBuffers = 1;
        abl.mBuffers[0].mNumberChannels = channels;
        abl.mBuffers[0].mDataByteSize = chunk * 2 * channels;
        abl.mBuffers[0].mData = buf;
        UInt32 frames = chunk;
        st = ExtAudioFileRead(in, &frames, &abl);
        if (st != noErr || frames == 0) break;
        [out appendBytes:buf length:frames * 2 * channels];
    }
    free(buf);
    ExtAudioFileDispose(in);
    if (!out.length) { if (msg) *msg = @"empty"; return nil; }
    return out;
}

#pragma mark - 编码并写 ADTS（头交给系统）

+ (BOOL)writeADTSFromPCM:(NSData *)pcm
                     rate:(double)rate
                 channels:(UInt32)channels
                   toPath:(NSString *)outPath
                  message:(NSString **)msg
                 duration:(double *)durOut {
    AudioStreamBasicDescription inDesc = SLKSPCMDesc(rate, channels);
    AudioStreamBasicDescription outDesc;
    memset(&outDesc, 0, sizeof(outDesc));
    outDesc.mFormatID = kAudioFormatMPEG4AAC;
    outDesc.mSampleRate = rate;
    outDesc.mChannelsPerFrame = channels;

    AudioConverterRef conv = NULL;
    OSStatus st = AudioConverterNew(&inDesc, &outDesc, &conv);
    if (st != noErr || !conv) {
        if (msg) *msg = [NSString stringWithFormat:@"convnew=%d", (int)st];
        return NO;
    }
    UInt32 bitrate = channels > 1 ? 96000 : (rate >= 32000 ? 64000 : 48000);
    AudioConverterSetProperty(conv, kAudioConverterEncodeBitRate, sizeof(bitrate), &bitrate);

    // 取编码器实际输出格式（mFramesPerPacket 等由系统填），AudioFile 建 ADTS 时要用
    AudioStreamBasicDescription actual;
    memset(&actual, 0, sizeof(actual));
    UInt32 asz = sizeof(actual);
    st = AudioConverterGetProperty(conv, kAudioConverterCurrentOutputStreamDescription, &asz, &actual);
    if (st != noErr) {
        AudioConverterDispose(conv);
        if (msg) *msg = [NSString stringWithFormat:@"outdesc=%d", (int)st];
        return NO;
    }

    AudioFileID fileID = NULL;
    st = AudioFileCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:outPath],
                               kAudioFileAAC_ADTSType, &actual,
                               kAudioFileFlags_EraseFile, &fileID);
    if (st != noErr || !fileID) {
        AudioConverterDispose(conv);
        if (msg) *msg = [NSString stringWithFormat:@"create=%d", (int)st];
        return NO;
    }

    SLKSFeed feed;
    feed.pcm = (const UInt8 *)pcm.bytes;
    feed.totalFrames = (UInt32)(pcm.length / (2 * channels));
    feed.pos = 0;
    feed.channels = channels;

    const UInt32 maxPackets = 32;
    const UInt32 bufSize = 1024 * maxPackets;
    UInt8 *outBuf = (UInt8 *)malloc(bufSize);
    AudioStreamPacketDescription *descs =
        (AudioStreamPacketDescription *)malloc(sizeof(AudioStreamPacketDescription) * maxPackets);
    BOOL ok = (outBuf && descs);
    SInt64 packetIndex = 0;

    while (ok) {
        AudioBufferList abl;
        abl.mNumberBuffers = 1;
        abl.mBuffers[0].mNumberChannels = channels;
        abl.mBuffers[0].mDataByteSize = bufSize;
        abl.mBuffers[0].mData = outBuf;
        UInt32 packets = maxPackets;
        st = AudioConverterFillComplexBuffer(conv, SLKSFeedProc, &feed, &packets, &abl, descs);
        if (packets == 0) break;
        for (UInt32 i = 0; i < packets; i++) {
            UInt32 off = descs[i].mStartOffset > 0 ? (UInt32)descs[i].mStartOffset : 0;
            UInt32 len = descs[i].mDataByteSize;
            if (!len || off + len > bufSize) continue;
            AudioStreamPacketDescription pd;
            pd.mStartOffset = 0;
            pd.mVariableFramesInPacket = 0;
            pd.mDataByteSize = len;
            UInt32 onePacket = 1;
            // 参数顺序是 inStartingPacket 在前、ioNumPackets 在后，别写反
            OSStatus w = AudioFileWritePackets(fileID, false, (UInt32)len, &pd, packetIndex, &onePacket, outBuf + off);
            if (w != noErr) {
                ok = NO;
                if (msg) *msg = [NSString stringWithFormat:@"write=%d", (int)w];
                break;
            }
            packetIndex += 1;
        }
        if (st != noErr) break;   // 输入读尽会带状态返回，包已写完，正常收尾
    }

    if (descs) free(descs);
    if (outBuf) free(outBuf);
    AudioConverterDispose(conv);
    // ADTS 头由 AudioFile 维护，必须正常 Close 收尾
    OSStatus cs = AudioFileClose(fileID);
    if (cs != noErr && ok) {
        ok = NO;
        if (msg) *msg = [NSString stringWithFormat:@"close=%d", (int)cs];
    }
    if (ok && durOut) {
        *durOut = (double)feed.totalFrames / rate;
    }
    return ok;
}

#pragma mark - 回验

/// 用系统解码器把写出来的文件读一遍：读得出数据才算「播得出来」
+ (double)decodableDurationAtPath:(NSString *)path {
    ExtAudioFileRef in = NULL;
    if (ExtAudioFileOpenURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], &in) != noErr || !in) {
        return 0;
    }
    AudioStreamBasicDescription fileFmt;
    UInt32 sz = sizeof(fileFmt);
    double rate = 16000;
    if (ExtAudioFileGetProperty(in, kExtAudioFileProperty_FileDataFormat, &sz, &fileFmt) == noErr && fileFmt.mSampleRate > 0) {
        rate = fileFmt.mSampleRate;
    }
    AudioStreamBasicDescription client = SLKSPCMDesc(rate, 1);
    if (ExtAudioFileSetProperty(in, kExtAudioFileProperty_ClientDataFormat, sizeof(client), &client) != noErr) {
        ExtAudioFileDispose(in);
        return 0;
    }
    UInt32 chunk = 2048;
    UInt16 *buf = (UInt16 *)malloc(chunk * 2);
    if (!buf) { ExtAudioFileDispose(in); return 0; }
    UInt32 total = 0;
    while (1) {
        AudioBufferList abl;
        abl.mNumberBuffers = 1;
        abl.mBuffers[0].mNumberChannels = 1;
        abl.mBuffers[0].mDataByteSize = chunk * 2;
        abl.mBuffers[0].mData = buf;
        UInt32 frames = chunk;
        if (ExtAudioFileRead(in, &frames, &abl) != noErr || frames == 0) break;
        total += frames;
    }
    free(buf);
    ExtAudioFileDispose(in);
    return total ? (double)total / rate : 0;
}

#pragma mark - 对外

+ (NSData *)adtsDataFromFile:(NSString *)srcPath duration:(double *)durOut {
    if (!srcPath.length || ![[NSFileManager defaultManager] fileExistsAtPath:srcPath]) return nil;
    NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:@"slks_writeback.aac"];
    [[NSFileManager defaultManager] removeItemAtPath:tmp error:nil];
    NSString *msg = nil;
    NSData *pcm = [self pcmFromFile:srcPath rate:16000 channels:1 message:&msg];
    if (!pcm.length) {
        SLLog(@"SLKS-WRITER: decode fail %@ (%@)", srcPath.lastPathComponent, msg ?: @"?");
        return nil;
    }
    double dur = 0;
    if (![self writeADTSFromPCM:pcm rate:16000 channels:1 toPath:tmp message:&msg duration:&dur]) {
        SLLog(@"SLKS-WRITER: encode fail (%@)", msg ?: @"?");
        [[NSFileManager defaultManager] removeItemAtPath:tmp error:nil];
        return nil;
    }
    NSData *data = [NSData dataWithContentsOfFile:tmp];
    [[NSFileManager defaultManager] removeItemAtPath:tmp error:nil];
    if (durOut) *durOut = dur;
    return data;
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
    return frames ? (double)frames / 16000.0 : 0;
}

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

    SLLog(@"SLKS-WRITER: target head=%@ ext=%@",
          [self headHexOfPath:targetPath], targetPath.pathExtension ?: @"(nil)");

    // 判定容器以「文件头」为准，扩展名只在文件还不存在/为空时兜底：
    // 万一快手的 .aac 里其实是 MP4 盒子，就该按 m4a 原样写，别硬转 ADTS。
    BOOL exists = [[NSFileManager defaultManager] fileExistsAtPath:targetPath];
    BOOL targetADTS = exists ? [self isADTSFileAtPath:targetPath]
                             : [targetPath.pathExtension.lowercaseString isEqualToString:@"aac"];

    if (!targetADTS) {
        // 同容器（m4a 之类）直接原样写，不做转码
        NSData *raw = [NSData dataWithContentsOfFile:srcPath];
        if (!raw.length) return NO;
        BOOL ok = [self overwritePath:targetPath withData:raw];
        if (lenOut) *lenOut = raw.length;
        return ok;
    }

    // ADTS 目标：按原文件的采样率 / 声道重编，避免参数不一致被判坏
    SLKSParams srcParams = [self paramsFromADTSAtPath:targetPath];
    double rate = srcParams.valid ? srcParams.sampleRate : 16000;
    UInt32 channels = srcParams.valid ? srcParams.channels : 1;
    SLLog(@"SLKS-WRITER: adts params rate=%.0f ch=%u profile=%u valid=%d",
          rate, (unsigned)channels, (unsigned)srcParams.profile, srcParams.valid ? 1 : 0);

    // 逐组参数重试：编码器对某些采样率/声道组合是直接拒的（日志里 convnew 错误就是这么来的），
    // 所以不能一把梭，按「原参数 → 44.1k / 22.05k / 16k + 单声道」往下退，哪组能编出可播的 ADTS 就用哪组。
    NSArray *cands = @[@[@(rate), @(channels)],
                       @[@(rate), @1],
                       @[@(44100), @(channels)],
                       @[@(44100), @1],
                       @[@(22050), @1],
                       @[@(16000), @1]];
    NSData *good = nil;
    double goodDur = 0;
    NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:@"slks_writeback.aac"];
    for (NSArray *c in cands) {
        double r = [c[0] doubleValue];
        UInt32 ch = (UInt32)[c[1] unsignedIntegerValue];
        NSString *msg = nil;
        NSData *pcm = [self pcmFromFile:srcPath rate:r channels:ch message:&msg];
        if (!pcm.length) {
            SLLog(@"SLKS-WRITER: 尝试 %.0f/%u 解码失败 %@", r, (unsigned)ch, msg ?: @"?");
            continue;
        }
        [[NSFileManager defaultManager] removeItemAtPath:tmp error:nil];
        double d = 0;
        if (![self writeADTSFromPCM:pcm rate:r channels:ch toPath:tmp message:&msg duration:&d]) {
            SLLog(@"SLKS-WRITER: 尝试 %.0f/%u 编码失败 %@", r, (unsigned)ch, msg ?: @"?");
            continue;
        }
        // 回验：系统解码器读不出东西就绝不用这组
        double check = [self decodableDurationAtPath:tmp];
        NSData *adts = [NSData dataWithContentsOfFile:tmp];
        SLLog(@"SLKS-WRITER: 尝试 %.0f/%u -> %luB 回验 %.2fs / %.2fs",
              r, (unsigned)ch, (unsigned long)adts.length, check, d);
        // 时长也要对得上：编出来只有一半长度说明喂数据/参数不对，宁可不写
        double expect = d > 0 ? d : 0;
        if (check >= 0.2 && adts.length > 16 && (expect <= 0 || check >= expect * 0.85)) {
            good = adts;
            goodDur = check;
            break;
        }
        SLLog(@"SLKS-WRITER: 尝试 %.0f/%u 回验不足，换参数", r, (unsigned)ch);
    }
    [[NSFileManager defaultManager] removeItemAtPath:tmp error:nil];
    if (!good.length) {
        SLLog(@"SLKS-WRITER: 所有参数组合都编不出可播的 ADTS，放弃替换，保留原声");
        return NO;
    }

    BOOL ok = [self overwritePath:targetPath withData:good];
    if (ok) {
        if (durOut) *durOut = goodDur;
        if (lenOut) *lenOut = good.length;
    }
    return ok;
}

@end
