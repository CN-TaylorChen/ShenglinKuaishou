// 语音替换
// CN-TaylorChen | github.com/CN-TaylorChen

#import "AWECAAudioReplacer.h"
#import "AWECAUtils.h"
#import "SLKSAudioWriter.h"
#import "SLLog.h"

#define kAWECATTSAudioPath @"AWECATTSAudioPath"

@implementation AWECAAudioReplacer

+ (instancetype)shared {
    static AWECAAudioReplacer *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[AWECAAudioReplacer alloc] init];
        [instance loadState];
    });
    return instance;
}

#pragma mark - 设置替换

- (BOOL)isUsingTTS {
    if (!self.enabled || !self.replacementAudioPath || !self.ttsAudioPath) return NO;
    return [self.replacementAudioPath isEqualToString:self.ttsAudioPath];
}

- (void)setReplacementFromPath:(NSString *)path completion:(void(^)(BOOL success))completion {
    if (!path || ![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        if (completion) completion(NO);
        return;
    }

    NSString *ext = path.pathExtension.lowercaseString;

    if ([ext isEqualToString:@"m4a"] || [ext isEqualToString:@"aac"]) {
        self.replacementAudioPath = path;
        self.enabled = YES;
        [self saveState];
        if (completion) completion(YES);
    } else {
        [AWECAUtils ensureDirectoriesExist];
        NSString *outputName = [NSString stringWithFormat:@"converted_%.0f.m4a",
                                [[NSDate date] timeIntervalSince1970]];
        NSString *outputPath = [[AWECAUtils importPath] stringByAppendingPathComponent:outputName];

        [AWECAUtils convertAudioAtPath:path toOutputPath:outputPath completion:^(BOOL success, NSError *error) {
            if (success) {
                self.replacementAudioPath = outputPath;
                self.enabled = YES;
                [self saveState];
                [AWECAUtils showToast:@"音频已转码并设置"];
            } else {
                [AWECAUtils showToast:@"音频转码失败"];
            }
            if (completion) completion(success);
        }];
    }
}

#pragma mark - TTS 替换

- (void)setReplacementFromTTSPath:(NSString *)path
                             text:(NSString *)text
                        voiceName:(NSString *)voiceName
                       completion:(void(^)(BOOL success))completion {
    if (!path || ![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        if (completion) completion(NO);
        return;
    }

    [AWECAUtils ensureDirectoriesExist];

    NSString *destDir = [AWECAUtils ttsVolcanoPath];

    NSString *cleanText = [AWECAUtils sanitizeFilename:text maxLength:20];
    NSString *cleanVoice = [AWECAUtils sanitizeFilename:voiceName maxLength:20];
    NSString *fileName = [NSString stringWithFormat:@"%@-%@.m4a", cleanText, cleanVoice];
    NSString *outputPath = [destDir stringByAppendingPathComponent:fileName];

    if ([[NSFileManager defaultManager] fileExistsAtPath:outputPath]) {
        fileName = [NSString stringWithFormat:@"%@-%@_%.0f.m4a", cleanText, cleanVoice, [[NSDate date] timeIntervalSince1970]];
        outputPath = [destDir stringByAppendingPathComponent:fileName];
    }

    NSString *ext = path.pathExtension.lowercaseString;
    NSString *originalPath = [path copy];

    if ([ext isEqualToString:@"m4a"] || [ext isEqualToString:@"aac"]) {
        [[NSFileManager defaultManager] removeItemAtPath:outputPath error:nil];
        NSError *err = nil;
        BOOL ok = [[NSFileManager defaultManager] copyItemAtPath:path toPath:outputPath error:&err];
        if (ok) {
            [[NSFileManager defaultManager] removeItemAtPath:originalPath error:nil];
            self.replacementAudioPath = outputPath;
            self.enabled = YES;
            [self saveState];
        }
        if (completion) completion(ok);
    } else {
        [AWECAUtils convertAudioAtPath:path toOutputPath:outputPath completion:^(BOOL success, NSError *error) {
            if (success) {
                [[NSFileManager defaultManager] removeItemAtPath:originalPath error:nil];
                self.replacementAudioPath = outputPath;
                self.enabled = YES;
                [self saveState];
            } else {
                [AWECAUtils showToast:@"音频转码失败"];
            }
            if (completion) completion(success);
        }];
    }
}

#pragma mark - 清除

- (void)clearReplacement {
    self.enabled = NO;
    self.replacementAudioPath = nil;
    [self saveState];
    [AWECAUtils showToast:@"已关闭语音替换"];
}

- (void)consumeReplacement {
    self.enabled = NO;
    self.replacementAudioPath = nil;
    self.ttsAudioPath = nil;
    [self saveState];
}

#pragma mark - 执行替换

- (BOOL)replaceAudioAtPath:(NSString *)targetPath {
    self.lastWriteOK = NO;
    self.lastWrittenDuration = 0;
    if (!self.enabled || !self.replacementAudioPath) {
        return NO;
    }

    if (![[NSFileManager defaultManager] fileExistsAtPath:self.replacementAudioPath]) {
        [self clearReplacement];
        return NO;
    }

    // v0.1.2：必须「就地覆写」保留 inode —— 快手在录音完成回调里往往已经用
    // NSFileHandle / FILE* / AVAsset(NSURL) 打开了旧文件；remove+copy 会换新 inode，
    // 那些已打开的句柄仍指向被删掉的旧 inode，读出来还是原声（日志 replace ok 却无效）。
    // dataWithContentsOfFile + writeToFile(atomically:NO) 直接截断写回同一 inode，
    // 已打开的句柄读到的就是新内容。

    // v0.1.5：快手（KMP 录音器）落盘的是 ADTS 裸流 .aac，声临合成的是 m4a（MP4 容器）。
    // 字节直接对拷 → 快手按 ADTS 解帧失败，表现就是「replace ok 但发出去还是原声/无声」。
    // 交给 SLKSAudioWriter：嗅探目标容器，是 ADTS 就先转成 16k 单声道 AAC-LC 再就地覆写。
    double dur = 0;
    NSUInteger len = 0;
    BOOL ok = [SLKSAudioWriter writeAudioFile:self.replacementAudioPath
                                       toPath:targetPath
                                     duration:&dur
                                        bytes:&len];
    SLLog(@"AWECA-REPLACE: in-place %@ len=%lu ok=%d dur=%.2f",
          targetPath.lastPathComponent, (unsigned long)len, ok ? 1 : 0, dur);

    if (ok) {
        // 自检：读回头 4 字节，确认落下去的确实是快手能解的帧
        NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:targetPath];
        NSData *head = fh ? [fh readDataOfLength:4] : nil;
        @try { [fh closeFile]; } @catch (NSException *e) {}
        const UInt8 *b = head.bytes;
        SLLog(@"AWECA-REPLACE: verify head=%02X%02X%02X%02X adts=%d",
              head.length > 0 ? b[0] : 0, head.length > 1 ? b[1] : 0,
              head.length > 2 ? b[2] : 0, head.length > 3 ? b[3] : 0,
              [SLKSAudioWriter isADTSData:head] ? 1 : 0);
    }
    self.lastWriteOK = ok;
    self.lastWrittenDuration = ok ? dur : 0;
    return ok;
}

#pragma mark - 持久化

- (void)saveState {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setBool:self.enabled forKey:kAWECAReplacementEnabled];
    [defaults setObject:self.replacementAudioPath forKey:kAWECAReplacementAudioPath];
    [defaults setObject:self.ttsAudioPath forKey:kAWECATTSAudioPath];
    [defaults synchronize];
}

- (void)loadState {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    self.enabled = [defaults boolForKey:kAWECAReplacementEnabled];
    self.replacementAudioPath = [defaults objectForKey:kAWECAReplacementAudioPath];
    self.ttsAudioPath = [defaults objectForKey:kAWECATTSAudioPath];

    if (self.replacementAudioPath && ![[NSFileManager defaultManager] fileExistsAtPath:self.replacementAudioPath]) {
        self.enabled = NO;
        self.replacementAudioPath = nil;
        [self saveState];
    }

    // v0.5.1：一次性装填不跨进程（SLVoicePack 的 oneShotPending 只在内存里）。
    // 启动时槽里若还留着 enabled + path，那一定是上一进程没消费掉的残留：
    //   · 旧版本「录音转音色」的 TTS 结果会被塞进这里（previewOnly:NO），且从不带来源标记；
    //   · 崩溃 / 被系统杀掉时，正常装填的那一发也来不及消费。
    // 旧行为是让它一直挂着，状态栏显示「替换 开 · 槽位有文件 · 来源 无」——
    // 私聊闸门据此误判「已装填」而放行原声（替换永远不生效），评论区则拿上一条的
    // 合成音直替换本次录音（表现为「合成完还要延迟一会儿才填充」）。
    // 一次性装填的语义本来就是「发完就没、重启回原声」，这里直接清干净，别留着骗判定。
    if (self.enabled && self.replacementAudioPath.length) {
        self.enabled = NO;
        self.replacementAudioPath = nil;
        [self saveState];
    }
    if (self.ttsAudioPath && ![[NSFileManager defaultManager] fileExistsAtPath:self.ttsAudioPath]) {
        self.ttsAudioPath = nil;
        [self saveState];
    }
}

@end
