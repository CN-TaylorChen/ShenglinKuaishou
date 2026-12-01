// 录音转音色
// CN-TaylorChen | github.com/CN-TaylorChen

#import "AWECARecordEnhance.h"
#import "AWECATTSManager.h"
#import "AWECAAudioReplacer.h"
#import "AWECAUtils.h"
#import "AWECATOSUploader.h"
#import "SLVoicePack.h"
#import "SLAuditionPanel.h"
#import "SLEntry.h"
#import "SLLog.h"
#import "SLKSAudioWriter.h"
#import <UIKit/UIKit.h>

// 录音文件识别标准版：submit 提交 + query 轮询（两段式异步）
// 标准版只收公网音频 URL，本地录音需先经 TOS 上传（见 AWECATOSUploader）
// 文档：https://www.volcengine.com/docs/6561/1354868
#define kASRSubmitURL         @"https://openspeech.bytedance.com/api/v3/auc/bigmodel/submit"
#define kASRQueryURL          @"https://openspeech.bytedance.com/api/v3/auc/bigmodel/query"
#define kASRDefaultResourceId @"volc.seedasr.auc"   // 2.0 标准版；1.0 历史版为 volc.bigasr.auc
#define kEnhanceTimeout       120.0                 // 上传+排队+识别整体超时
#define kASRQueryInterval     3.0                   // query 轮询间隔（秒）
#define kASRMaxQueryRounds    30                    // 最多轮询 30 次（约 90 秒）
#define kASRSubmitRetries     2                     // submit 网络失败重试次数

static NSString *AWECAASRTrim(NSString *s) {
    if (![s isKindOfClass:[NSString class]]) return @"";
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static NSString *AWECAASRHeader(NSDictionary *headers, NSString *key) {
    id v = headers[key];
    if (!v) {
        for (NSString *k in headers) {
            if ([k caseInsensitiveCompare:key] == NSOrderedSame) { v = headers[k]; break; }
        }
    }
    if ([v isKindOfClass:[NSString class]]) return v;
    if ([v respondsToSelector:@selector(stringValue)]) return [v stringValue];
    return nil;
}

static NSString *AWECAASRCodeHint(NSString *code) {
    if ([code isEqualToString:@"45000030"]) return @"标准版识别未开通：火山控制台「服务管理」→ 录音文件识别 → 开通标准版资源（volc.seedasr.auc / volc.bigasr.auc）。极速版已不开放，勿再选极速版";
    if ([code isEqualToString:@"45000001"]) return @"请求参数无效（可能是音频 URL 无法下载或格式不支持）";
    if ([code isEqualToString:@"45000002"]) return @"空音频";
    if ([code isEqualToString:@"45000151"]) return @"音频格式不正确";
    if ([code isEqualToString:@"45000132"]) return @"音频超过大小限制";
    if ([code isEqualToString:@"55000031"]) return @"服务器繁忙，请稍后重试";
    return nil;
}

@interface AWECARecordEnhance ()
@property (nonatomic, assign) BOOL armed;
@property (nonatomic, assign) BOOL busy;
@property (nonatomic, copy) NSString *inFlightPath;
@property (nonatomic, copy) NSString *inFlightStamp;    // 流水线启动时目标文件的指纹，防止覆盖已被改动的文件
@property (nonatomic, copy) NSString *lastEnhancedPath;
@property (nonatomic, copy) NSString *lastEnhancedStamp; // 成功结果对应的文件指纹，路径复用时不误命中缓存
@property (nonatomic, copy) NSString *lastFailedPath;
@property (nonatomic, copy) NSString *lastFailedStamp;
@property (nonatomic, copy) NSString *lastMessage;
@property (nonatomic, strong) NSMutableArray *waiters;   // 元素：@{@"path": 路径, @"block": completion}
@property (nonatomic, assign) BOOL finishedOnce;
@property (nonatomic, assign) NSUInteger pipelineEpoch;
@property (nonatomic, assign) BOOL cancelledTake;
@property (nonatomic, assign) CFAbsoluteTime cancelStamp; // 取消后待消费的残留标记，供钩子识别取消的 DidFinishRecording
@property (nonatomic, copy) NSString *lastASRText;
@property (nonatomic, copy) NSString *inFlightSourcePath;         // 在飞流水线对应的源路径（取消精确作废用）
@property (nonatomic, strong) NSMutableSet<NSString *> *abortedWaiterPaths;   // 被取消的排队 waiter
@end

@implementation AWECARecordEnhance

+ (instancetype)shared {
    static AWECARecordEnhance *inst;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        inst = [[AWECARecordEnhance alloc] init];
        inst.waiters = [NSMutableArray array];
        inst.abortedWaiterPaths = [NSMutableSet set];
        inst->_enhanceEnabled = [[NSUserDefaults standardUserDefaults] boolForKey:kAWECAEnhanceEnabled];
    });
    return inst;
}

+ (BOOL)shouldShowStatusDot {
    AWECARecordEnhance *enhance = [AWECARecordEnhance shared];
    return [AWECAAudioReplacer shared].enabled || enhance.enhanceEnabled;
}

- (void)setEnhanceEnabled:(BOOL)enhanceEnabled {
    if (_enhanceEnabled == enhanceEnabled) return;
    _enhanceEnabled = enhanceEnabled;
    [[NSUserDefaults standardUserDefaults] setBool:enhanceEnabled forKey:kAWECAEnhanceEnabled];
    [[NSUserDefaults standardUserDefaults] synchronize];
    [AWECARecordEnhance refreshStatusDots];
}

static void AWECAWalkHideStatusDots(UIView *v, BOOL hide) {
    if (v.tag == kAWECAStatusDotTag) v.hidden = hide;
    for (UIView *s in v.subviews) AWECAWalkHideStatusDots(s, hide);
}

+ (void)refreshStatusDots {
    BOOL hide = ![self shouldShowStatusDot];
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) AWECAWalkHideStatusDots(w, hide);
    }
}

- (void)armFromCommentButton {
    self.armed = YES;
}

- (void)markCommentTakeStarted {
    self.armed = YES;
    self.cancelledTake = NO; // 新录音开始，此前的取消不再相关
}

- (void)markCommentTakeCancelled {
    self.armed = NO;
    self.cancelStamp = CFAbsoluteTimeGetCurrent();
    // 状态标记（非时间窗口）：取消后任何迟到的 DidFinishRecording 都是这一遍的残留，
    // 直到下次 markCommentTakeStarted 才放行——主线程忙时完成回调可能迟到任意久
    self.cancelledTake = YES;
    // 取消时必须作废在飞流水线：否则取消的录音会白跑上传+识别+合成，
    // 其结果（成功/失败）还会写入路径缓存，导致抖音复用同一路径时后续录音全部假提示
    [self invalidatePipeline:@"已取消，保留原声"];
}

// 私聊场景：armed 独立于评论区，取消作废逻辑完全复用（评论区与私聊 UI 互斥，同一时刻只会有一个在录音）
// v0.1.22：取消标记只在「取消后 1 秒内」算数。
// 原来它是个直到下次 start 才清的粘滞位，而快手的 start 钩子经常不命中（日志里从没出现过），
// 于是一次取消之后所有后续录音都被判成 cancelled，评论区替换就时好时坏。
- (BOOL)isCancelFresh {
    if (!self.cancelledTake) return NO;
    return (CFAbsoluteTimeGetCurrent() - self.cancelStamp) < 1.0;
}

- (void)invalidatePipeline:(NSString *)message {
    if (!self.busy) return;
    self.pipelineEpoch += 1;
    self.finishedOnce = YES;
    self.busy = NO;
    self.inFlightSourcePath = nil;
    NSString *p = self.inFlightPath; // 先保存再清空：flush 时让路径匹配的 waiter 收到取消消息（而非"任务冲突"）
    self.inFlightPath = nil;
    self.inFlightStamp = nil;
    self.lastMessage = message;
    [self flushWaitersOk:NO path:p message:message];
}

// 文件指纹：size + 修改时间。抖音取消后重录常复用同一路径，仅靠路径判断会把旧结果错判给新文件
- (NSString *)fileStampForPath:(NSString *)path {
    if (!path.length) return nil;
    NSDictionary *attr = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
    if (!attr) return nil;
    return [NSString stringWithFormat:@"%llu|%@",
            (unsigned long long)attr.fileSize, attr.fileModificationDate];
}

- (BOOL)hasVolcanoCredentials {
    AWECATTSManager *mgr = [AWECATTSManager shared];
    return mgr.accessToken.length > 0 || mgr.appID.length > 0;
}

- (BOOL)hasArmedLocalAudio {
    AWECAAudioReplacer *r = [AWECAAudioReplacer shared];
    NSString *p = r.replacementAudioPath;
    if (!r.enabled || !p.length) return NO;
    // v0.5.1：必须认 SLVoicePack 的一次性装填标记，不能只看 replacer.enabled + path。
    // 旧版本的录音转音色流水线（synthesizeVolcanoPreviewText）会把合成结果塞进槽位，
    // 只置 enabled/path、不带来源标记；加上 replacer 状态是落盘持久化的，而
    // oneShotPending 刻意不落盘 —— 于是出现「替换开 + 槽位有文件 + 来源无」的脏槽。
    // 脏槽让这里误判 YES → 私聊 gate 放行原声（替换失效）、评论区跳过 ASR 合成
    // （用上一条的合成音直替换本条，表现为「延迟填充」）。只有正规装填
    // （armPack / SLTTSPageArm 都会置 oneShotPending=YES）才算真的装了一发。
    if (![SLVoicePack isOneShotPending]) return NO;
    return [[NSFileManager defaultManager] fileExistsAtPath:p];
}

- (void)consumeArmedLocalAudio {
    [[AWECAAudioReplacer shared] consumeReplacement];
    [SLVoicePack setOneShotPending:NO];
}

- (BOOL)shouldRunForCommentRecording {
    if ([self hasArmedLocalAudio]) return NO;   // 本地直替换优先于识别合成
    // v0.1.16：去掉 armed 条件。快手的「评论录音开始」钩子经常不命中，
    // armed 一直是 0，导致评论区永远进不了流水线（日志里 CMT didFinish enh=1 之后什么都没发生）。
    // 这个回调本身就是评论语音落盘，已经足够作为触发点。
    return self.enhanceEnabled && [self hasVolcanoCredentials];
}

- (BOOL)shouldSkipStickyReplaceForPath:(NSString *)path {
    if (self.busy) return YES;
    // 装了本地音频就必须放行直替换：下面那条「enhanceEnabled && armed」是给
    // 「正在合成，别再拿原声覆盖」用的，会把语音包拦在门外
    if ([self hasArmedLocalAudio]) return NO;
    if (self.enhanceEnabled && self.armed) return YES;
    if (path.length && [self.lastEnhancedPath isEqualToString:path]) return YES;
    if (path.length && [self.lastFailedPath isEqualToString:path]) return YES;
    return NO;
}

- (void)beginIfNeededAtPath:(NSString *)path {
    [self waitForEnhancedPath:path completion:nil];
}

#pragma mark - 流水线等待

- (void)waitForEnhancedPath:(NSString *)path
                 completion:(void(^)(BOOL ok, NSString *message))completion {
    if (!path.length) {
        if (completion) completion(NO, nil);
        return;
    }
    // 文件不存在或为空（抖音取消时已删除/截断录音文件）：不启动流水线、不写缓存、不报错。
    // 这是取消场景的兜底——即使取消残留标记因"取消后极速重录"被提前清零，也绝不会去读已删的文件
    NSDictionary *attr = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
    if (!attr || attr.fileSize == 0) {
        if (completion) completion(NO, nil);
        return;
    }
    // 结果缓存早退：必须同时校验文件指纹，防止抖音复用同一路径时把旧结果错发给新录音
    NSString *stamp = [self fileStampForPath:path];
    if (!self.busy && stamp.length && self.lastEnhancedPath.length &&
        [self.lastEnhancedPath isEqualToString:path] && [self.lastEnhancedStamp isEqualToString:stamp]) {
        if (completion) completion(YES, self.lastMessage);
        return;
    }
    if (!self.busy && self.lastFailedPath.length &&
        [self.lastFailedPath isEqualToString:path] && [self.lastFailedStamp isEqualToString:stamp]) {
        if (completion) completion(NO, self.lastMessage);
        return;
    }
    if (completion) {
        [self.waiters addObject:@{ @"path": path, @"block": [completion copy] }];
    }
    if (self.busy) return;
    [self startPipelineAtPath:path];
}

// 只唤醒路径匹配的等待者；不匹配的（排队中的下一条）不再当冲突丢弃——
// 快照化后每条录音的流水线路径彼此不同，旧做法会把下一条误判成冲突。
// 正确行为：流水线结束后自动起跑队列中下一条的流水线，其 waiter 继续等待。
// 用户已取消的那条（abortedWaiterPaths 命中）以"已取消"唤醒，绝不重放。
- (void)flushWaitersOk:(BOOL)ok path:(NSString *)path message:(NSString *)msg {
    NSArray *list = [self.waiters copy];
    [self.waiters removeAllObjects];
    NSMutableArray *queued = [NSMutableArray array];
    for (NSDictionary *entry in list) {
        void (^cb)(BOOL, NSString *) = entry[@"block"];
        NSString *wPath = entry[@"path"];
        // 逐个异常隔离：单个 waiter 回调抛异常（如回调里消息发到已析构对象）绝不能向上冒泡——
        // 否则会打断调用方（取消钩子里 %orig 还没执行，抖音原生录音状态就卡死）
        @try {
            if (path.length > 0 && [wPath isEqualToString:path]) {
                [self.abortedWaiterPaths removeObject:wPath];
                cb(ok, msg);
            } else if ([self.abortedWaiterPaths containsObject:wPath]) {
                [self.abortedWaiterPaths removeObject:wPath];
                cb(NO, @"已取消，保留原声");
            } else {
                [queued addObject:entry];
            }
        } @catch (NSException *e) {
            NSLog(@"AWECA-IM: waiter exception swallowed: %@", e);
        }
    }
    self.waiters = queued;
    // 队列不为空且流水线已空闲：起跑下一条（其 waiter 留在队列里等完成回调）
    if (queued.count > 0 && !self.busy) {
        NSString *next = queued[0][@"path"];
        if (next.length) [self startPipelineAtPath:next];
    }
}

- (void)finishPipelineOk:(BOOL)ok path:(NSString *)path message:(NSString *)msg {
    if (self.finishedOnce) return;
    self.finishedOnce = YES;
    self.pipelineEpoch += 1;
    self.busy = NO;
    self.inFlightPath = nil;
    self.inFlightStamp = nil;
    self.inFlightSourcePath = nil;
    self.lastMessage = msg;
    NSString *stamp = [self fileStampForPath:path];
    if (ok && stamp.length) {
        self.lastEnhancedPath = path;
        self.lastEnhancedStamp = stamp;
        self.lastFailedPath = nil;
        self.lastFailedStamp = nil;
    } else {
        self.lastFailedPath = path;
        self.lastFailedStamp = stamp; // stamp 为 nil（文件已不在）时不会命中早退，允许下次重试
        if (ok) {
            self.lastEnhancedPath = nil;
            self.lastEnhancedStamp = nil;
        }
    }
    // v0.1.20：私聊录音转语音已删除，不再有「合成没赶上发送 → 装填给下一条」这套兜底。

    [self flushWaitersOk:ok path:path message:msg];

    // 结论落在胶囊上：成功直接收球（颜色由胶囊自己按槽位落定）；失败原地转红并给一次重试。
    __weak typeof(self) weakRetry = self;
    NSString *retryPath = path;
    void (^retryBlock)(void) = ^{
        if (retryPath.length) [weakRetry startPipelineAtPath:retryPath];
    };
    SLLog(@"pipeline end ok=%d path=%@ msg=%@", ok, path.lastPathComponent, msg);
    SLFloatTTSEnd(ok, msg, retryBlock);
}

- (void)startPipelineAtPath:(NSString *)path {
    self.busy = YES;
    self.finishedOnce = NO;
    self.inFlightPath = path;
    self.inFlightStamp = [self fileStampForPath:path];
    self.lastFailedPath = nil;
    self.lastFailedStamp = nil;
    NSUInteger epoch = ++self.pipelineEpoch;

    // 进度不再弹 toast：全部长在悬浮胶囊里（识别中 → 合成中 → 绿球/红球）。
    // toast 是全局黑框，和球的颜色各说各话，用户得先看两处才知道在干嘛。
    SLLog(@"pipeline start path=%@", path.lastPathComponent);
    __weak typeof(self) weakSelfCancel = self;
    SLFloatTTSBeginWithTitle(@"识别中", kEnhanceTimeout, ^{
        SLLog(@"pipeline cancelled by user");
        [weakSelfCancel invalidatePipeline:@"已取消"];
        // 取消不能走失败态：红字停 2.6 秒再收，收完没人刷颜色，球就挂在合成蓝上。
        SLFloatTTSAbort(@"已取消，原声保留");
    });

    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kEnhanceTimeout * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (weakSelf.pipelineEpoch != epoch) return;
        [weakSelf finishPipelineOk:NO path:path message:@"识别合成超时，已保留原声"];
    });

    [self recognizeAudioAtPath:path completion:^(NSString *text, NSString *error) {
        if (weakSelf.finishedOnce || weakSelf.pipelineEpoch != epoch) return;
        if (!text.length) {
            SLLog(@"ASR 失败: %@", error);
            [weakSelf finishPipelineOk:NO path:path message:error.length ? error : @"识别失败，已保留原声"];
            return;
        }
        weakSelf.lastASRText = text;
        SLLog(@"ASR ok len=%lu text=%@", (unsigned long)text.length,
              text.length > 40 ? [[text substringToIndex:40] stringByAppendingString:@"…"] : text);
        SLFloatTTSPhase(@"合成中");
        [[AWECATTSManager shared] synthesizeVolcanoPreviewText:text completion:^(BOOL success, NSString *audioPath, NSString *ttsError) {
            if (weakSelf.finishedOnce || weakSelf.pipelineEpoch != epoch) return;
            if (!success || !audioPath.length) {
                SLLog(@"TTS 失败: %@", ttsError ?: @"(无路径)");
                [weakSelf finishPipelineOk:NO path:path message:ttsError.length ? [NSString stringWithFormat:@"%@，已保留原声", ttsError] : @"合成失败，已保留原声"];
                return;
            }
            SLLog(@"TTS ok file=%@ %.1fKB", audioPath.lastPathComponent,
                  [[[NSFileManager defaultManager] attributesOfItemAtPath:audioPath error:nil][NSFileSize] unsignedLongLongValue] / 1024.0);
            // 文件指纹保护：目标文件若已被改动（典型：路径被新录音复用），绝不安装，
            // 否则会 removeItem + copy 把别人/新录音的文件物理替换掉
            if (![weakSelf.inFlightStamp isEqualToString:[weakSelf fileStampForPath:path]]) {
                SLLog(@"安装放弃：文件已被改动 %@", path.lastPathComponent);
                [weakSelf finishPipelineOk:NO path:path message:@"录音文件已被改动，保留原声"];
                return;
            }
            [weakSelf installSynthesizedAudio:audioPath ontoPath:path completion:^(BOOL installed) {
                if (weakSelf.finishedOnce || weakSelf.pipelineEpoch != epoch) return;
                if (installed) {
                    [weakSelf finishPipelineOk:YES path:path message:@"已转换为所选音色"];
                } else {
                    SLLog(@"安装失败：写不进 %@", path.lastPathComponent);
                    [weakSelf finishPipelineOk:NO path:path message:@"写入失败，已保留原声"];
                }
            }];
        }];
    }];
}

#pragma mark - 语音识别

- (NSString *)audioFormatForPath:(NSString *)path {
    NSString *ext = path.pathExtension.lowercaseString;
    if ([ext isEqualToString:@"m4a"] || [ext isEqualToString:@"aac"] ||
        [ext isEqualToString:@"mp3"] || [ext isEqualToString:@"wav"] ||
        [ext isEqualToString:@"ogg"] || [ext isEqualToString:@"mp4"]) {
        return ext;
    }
    if ([ext isEqualToString:@"caf"]) return @"aac";
    return @"m4a";
}

- (NSString *)textFromASRJSON:(NSDictionary *)json {
    id result = json[@"result"];
    if ([result isKindOfClass:[NSString class]]) return [(NSString *)result stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([result isKindOfClass:[NSDictionary class]]) {
        NSString *text = result[@"text"];
        if (text.length) return [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSArray *utterances = result[@"utterances"];
        if ([utterances isKindOfClass:[NSArray class]]) {
            NSMutableString *buf = [NSMutableString string];
            for (id u in utterances) {
                if (![u isKindOfClass:[NSDictionary class]]) continue;
                NSString *t = u[@"text"];
                if (t.length) [buf appendString:t];
            }
            if (buf.length) return [buf stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        }
    }
    NSString *text = json[@"text"];
    if ([text isKindOfClass:[NSString class]] && text.length) {
        return [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    }
    return nil;
}

- (void)recognizeAudioAtPath:(NSString *)path completion:(void(^)(NSString *text, NSString *error))completion {
    NSString *wavPath = [path stringByAppendingString:@".aweca.wav"];
    SLLog(@"ASR begin src=%@", path.lastPathComponent);
    [AWECAUtils convertAudioAtPath:path toWAV16kPath:wavPath completion:^(BOOL success, NSError *error) {
        if (!success) SLLog(@"ASR 转 16k wav 失败（改用原文件）: %@", error.localizedDescription ?: @"?");
        NSString *sendPath = success ? wavPath : path;
        [self uploadThenRecognizeAtPath:sendPath completion:^(NSString *text, NSString *err) {
            [[NSFileManager defaultManager] removeItemAtPath:wavPath error:nil];
            if (completion) completion(text, err);
        }];
    }];
}

#pragma mark - 标准版识别（TOS 上传 + submit + query 轮询）

// 上传录音到 TOS 拿公网 URL → submit → 轮询 query → 删除对象，文本原样回调给 TTS 合成
- (void)uploadThenRecognizeAtPath:(NSString *)path completion:(void(^)(NSString *text, NSString *error))completion {
    if (![AWECATOSUploader hasCredentials]) {
        SLLog(@"ASR 中止：未配置 TOS（AK/SK/Bucket）");
        if (completion) completion(nil, @"未配置 TOS：请先在「识别」设置里填写 AK/SK/Bucket/区域，已保留原声");
        return;
    }
    NSString *ext = path.pathExtension.lowercaseString;
    if (!ext.length) ext = @"wav";
    NSString *objectKey = [NSString stringWithFormat:@"aweca-asr/%@.%@", [[NSUUID UUID] UUIDString], ext];

    // 上传阶段的提示也归胶囊管（仍是「识别中」），这里不再弹 toast
    SLLog(@"TOS 上传开始 %@ (%luB)", path.lastPathComponent,
          (unsigned long)[[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil].fileSize);
    [AWECATOSUploader uploadFileAtPath:path objectKey:objectKey completion:^(NSString *url, NSError *error) {
        SLLog(@"TOS 上传结果 url=%d err=%@", url.length ? 1 : 0, error.localizedDescription ?: @"(nil)");
        if (!url.length) {
            NSString *msg = error.localizedDescription ?: @"上传失败";
            if (completion) completion(nil, [NSString stringWithFormat:@"%@，已保留原声", msg]);
            return;
        }
        [self submitASRWithURL:url
                        format:([ext isEqualToString:@"wav"] ? @"wav" : [self audioFormatForPath:path])
                    completion:^(NSString *text, NSString *err) {
            [AWECATOSUploader deleteObject:objectKey completion:nil]; // 识别后清理，避免堆积
            if (completion) completion(text, err);
        }];
    }];
}

// submit：提交音频 URL，成功（X-Api-Status-Code=20000000）后进入 query 轮询
- (void)submitASRWithURL:(NSString *)url format:(NSString *)format
              completion:(void(^)(NSString *text, NSString *error))completion {
    AWECATTSManager *mgr = [AWECATTSManager shared];
    NSString *requestId = [[NSUUID UUID] UUIDString]; // submit 与 query 复用同一个 UUID
    NSMutableDictionary *audioDict = [@{
        @"url": url,
        @"format": format.length ? format : @"wav",
        @"language": @"zh-CN"
    } mutableCopy];
    if ([format isEqualToString:@"wav"]) {
        audioDict[@"codec"] = @"raw";
        audioDict[@"rate"] = @16000;
        audioDict[@"bits"] = @16;
        audioDict[@"channel"] = @1;
    }
    NSDictionary *body = @{
        @"user": @{ @"uid": mgr.appID.length ? mgr.appID : @"aweca_user" },
        @"audio": audioDict,
        @"request": @{
            @"model_name": @"bigmodel",
            @"enable_itn": @YES,
            @"enable_punc": @YES
        }
    };
    [self postASRSubmit:body requestId:requestId attempt:0 completion:^(NSString *error) {
        if (error) { if (completion) completion(nil, error); return; }
        [self pollASRQuery:requestId attempt:0 completion:completion];
    }];
}

- (void)postASRSubmit:(NSDictionary *)body requestId:(NSString *)requestId attempt:(NSInteger)attempt
            completion:(void(^)(NSString *error))completion {
    [self postASRRequest:body url:kASRSubmitURL requestId:requestId includeSequence:YES
               completion:^(NSDictionary *json, NSString *statusCode, NSString *error) {
        (void)json;
        SLLog(@"ASR submit status=%@ err=%@", statusCode ?: @"(nil)", error ?: @"(nil)");
        if (!error && (!statusCode.length || [statusCode isEqualToString:@"20000000"] || [statusCode isEqualToString:@"0"])) {
            if (completion) completion(nil); // 提交成功（响应体为空）
            return;
        }
        // 网络类错误重试；接口返回的错误码不重试
        if (error && attempt + 1 < kASRSubmitRetries) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [self postASRSubmit:body requestId:requestId attempt:attempt + 1 completion:completion];
            });
            return;
        }
        if (completion) {
            if (error) completion([error stringByAppendingString:@"，已保留原声"]);
            else {
                NSString *hint = AWECAASRCodeHint(statusCode) ?: @"提交失败";
                completion([NSString stringWithFormat:@"识别提交错误(%@): %@，已保留原声", statusCode ?: @"未知", hint]);
            }
        }
    }];
}

// query 轮询：20000001/20000002 继续等，20000000 取 result.text，其余按错误码映射中文
- (void)pollASRQuery:(NSString *)requestId attempt:(NSInteger)attempt
          completion:(void(^)(NSString *text, NSString *error))completion {
    if (attempt >= kASRMaxQueryRounds) {
        if (completion) completion(nil, @"识别超时（轮询用尽），已保留原声");
        return;
    }
    NSTimeInterval delay = (attempt == 0) ? 1.0 : kASRQueryInterval;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self postASRRequest:@{} url:kASRQueryURL requestId:requestId includeSequence:NO
                   completion:^(NSDictionary *json, NSString *statusCode, NSString *error) {
            if (error) {
                // 网络抖动记一轮，继续轮询（整体受 120s 看门狗兜底）
                [self pollASRQuery:requestId attempt:attempt + 1 completion:completion];
                return;
            }
            if ([statusCode isEqualToString:@"20000000"] || [statusCode isEqualToString:@"0"]) {
                NSString *text = [self textFromASRJSON:json];
                if (completion) completion(text.length ? text : nil, text.length ? nil : @"未识别到文字");
                return;
            }
            if ([statusCode isEqualToString:@"20000001"] || [statusCode isEqualToString:@"20000002"]) {
                [self pollASRQuery:requestId attempt:attempt + 1 completion:completion];
                return;
            }
            if ([statusCode isEqualToString:@"20000003"]) {
                if (completion) completion(nil, @"未检测到人声（静音），已保留原声");
                return;
            }
            NSString *msg = json[@"message"] ?: json[@"msg"] ?: AWECAASRCodeHint(statusCode) ?: @"失败";
            if (completion) {
                completion(nil, [NSString stringWithFormat:@"识别错误(%@): %@，已保留原声",
                                 statusCode ?: @"未知", msg]);
            }
        }];
    });
}

// 通用 POST：submit / query 共用；statusCode 取自 X-Api-Status-Code 响应头
- (void)postASRRequest:(NSDictionary *)body
                    url:(NSString *)url
             requestId:(NSString *)requestId
       includeSequence:(BOOL)includeSequence
             completion:(void(^)(NSDictionary *json, NSString *statusCode, NSString *error))completion {
    AWECATTSManager *mgr = [AWECATTSManager shared];
    NSData *jsonData = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    if (!jsonData) jsonData = [NSData data];

    NSString *resourceId = AWECAASRTrim([[NSUserDefaults standardUserDefaults] stringForKey:kAWECAASRResourceId]);
    if (!resourceId.length) resourceId = kASRDefaultResourceId;

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
    req.HTTPMethod = @"POST";
    req.HTTPBody = jsonData;
    req.timeoutInterval = 30;
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [mgr applyVolcanoHTTPAuthToRequest:req];
    [req setValue:resourceId forHTTPHeaderField:@"X-Api-Resource-Id"];
    [req setValue:requestId forHTTPHeaderField:@"X-Api-Request-Id"];
    if (includeSequence) [req setValue:@"-1" forHTTPHeaderField:@"X-Api-Sequence"];

    [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        void (^done)(NSDictionary *, NSString *, NSString *) = ^(NSDictionary *j, NSString *code, NSString *err) {
            dispatch_async(dispatch_get_main_queue(), ^{ if (completion) completion(j, code, err); });
        };
        if (error) {
            done(nil, nil, [NSString stringWithFormat:@"识别网络错误: %@", error.localizedDescription]);
            return;
        }
        NSHTTPURLResponse *http = (NSHTTPURLResponse *)response;
        NSString *apiCode = AWECAASRHeader(http.allHeaderFields, @"X-Api-Status-Code");
        if (!apiCode.length) {
            done(nil, nil, @"识别响应异常（无状态码）");
            return;
        }
        NSDictionary *json = nil;
        if (data.length) {
            id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([obj isKindOfClass:[NSDictionary class]]) json = obj;
        }
        done(json, apiCode, nil);
    }] resume];
}

#pragma mark - 覆盖本次录音

- (void)installSynthesizedAudio:(NSString *)synthPath ontoPath:(NSString *)targetPath completion:(void(^)(BOOL ok))completion {
    if (![[NSFileManager defaultManager] fileExistsAtPath:synthPath]) {
        if (completion) completion(NO);
        return;
    }
    // v0.1.5：走和「装填直替换」同一条写回通道 —— 嗅探目标容器，ADTS 目标先转成
    // 16k 单声道 AAC-LC；并且就地覆写保留 inode（此前 remove+copy 会让快手已打开的
    // 句柄读到被删掉的旧 inode，日志成功但发出去是原声）。
    double dur = 0;
    NSUInteger len = 0;
    BOOL ok = [SLKSAudioWriter writeAudioFile:synthPath
                                       toPath:targetPath
                                     duration:&dur
                                        bytes:&len];
    SLLog(@"pipeline write-back %@ len=%lu dur=%.2f", ok ? @"ok" : @"失败",
          (unsigned long)len, dur);
    if (completion) completion(ok);
}

@end
