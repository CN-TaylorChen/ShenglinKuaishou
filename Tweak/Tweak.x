// 声音替换 Hook — 快手版（14.10.40 赛博版 / com.jiangjia.gif）
// 类名/方法签名经 IPA Mach-O 类名表 + selector 表实测确认。
// 抖音版靠 AWECommentAudioRecorderController.audioFilePath 定点替换；
// 快手的评论语音统一走 createVoiceAttachmentWithFilePath:duration: 建附件，
// 因此替换落在该入口（原始文件就地覆盖），后续上传/时长计算都读真实内容。

#import "AWECAHeaders.h"
#import "AWECAUtils.h"
#import "AWECADownloadManager.h"
#import "AWECAAudioReplacer.h"
#import "AWECACommentHeaderButton.h"
#import "AWECARecordEnhance.h"
#import "AWECATTSManager.h"
#import "SLEntry.h"
#import "SLLog.h"
#import "SLPrefs.h"
#import "SLWatchOnce.h"
#import "SLProfile.h"
#import "SLBallCommand.h"
#import "SLVoicePack.h"
#import "SLAuditionPanel.h"
#import "SLPipeline.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <UIKit/UIKit.h>

static void setupAttachmentHook(void);
static void setupCommentRecordHook(void);
static void setupIMRecordHook(void);

// 悬浮球状态桥
static void SLFloatPush(SLFloatState st) {
    if ([NSThread isMainThread]) {
        SLFloatSetState(st);
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{ SLFloatSetState(st); });
    }
}
static void SLFloatPushResult(BOOL ok) {
    (void)ok;
    SLFloatPush(SLFloatStateIdle);
}


#pragma mark - 快捷合成（#tts 口令）与试听

static void SLQuickTTSCore(NSString *text, void (^onFail)(void));

// 合成 → 装填 → 弹试听卡片
void SLQuickTTSFromText(NSString *text) {
    if (!text.length) return;
    SLQuickTTSCore(text, nil);
}

// 同上，但失败时把控制权交回调用方（口令场景用来把文字放回输入框、不发送）
void SLQuickTTSFromTextWithRestore(NSString *text, void (^onFail)(void)) {
    if (!text.length) { if (onFail) onFail(); return; }
    SLQuickTTSCore(text, onFail);
}

static void SLQuickTTSCore(NSString *text, void (^onFail)(void)) {
    SLFloatPush(SLFloatStateSynthesizing);
    SLLog(@"CMD tts begin len=%lu text=%@", (unsigned long)text.length, text);
    [[SLPipeline shared] synthesizeMessageText:text completion:^(BOOL ok, NSString *outPath, double dur, NSString *message) {
        if (!ok || !outPath.length) {
            SLLog(@"CMD tts fail: %@", message ?: @"?");
            SLFloatPush(SLFloatStateIdle);
            if (onFail) {
                onFail();
            } else {
                [AWECAUtils showToast:(message.length ? message : @"合成失败")];
            }
            return;
        }
        SLLog(@"CMD tts ok %@ %.2fs", outPath.lastPathComponent, dur);
        // 先装填：用户点「用这条」就已经能发，不用再等一次合成
        SLTTSPageArm(outPath, dur, nil, text);
        [SLAuditionPanel presentWithAudioPath:outPath duration:dur text:text
                                        onUse:^{
                                            SLLog(@"CMD tts use -> 保持装填");
                                            [AWECAUtils showToast:@"回快手录一条，松手就发这条"];
                                        }
                                     onCancel:^{
                                            SLLog(@"CMD tts cancel -> 清槽");
                                            SLClearArmedAudio();
                                        }
                                      onRetry:^{
                                            SLLog(@"CMD tts retry");
                                            SLQuickTTSCore(text, nil);
                                        }];
    }];
}

// 口令：#听 / #试听  →  试听槽位里已装填的那条
BOOL SLQuickAuditionArmed(void) {
    AWECAAudioReplacer *r = [AWECAAudioReplacer shared];
    NSString *p = r.replacementAudioPath;
    if (!r.enabled || !p.length) {
        SLLog(@"CMD audition: 槽位空");
        [AWECAUtils showToast:@"槽位是空的，先合成或选一条语音包"];
        return NO;
    }
    double dur = [AWECAUtils audioDurationAtPath:p];
    SLLog(@"CMD audition %@ %.2fs", p.lastPathComponent, dur);
    [SLAuditionPanel presentWithAudioPath:p duration:dur text:@"当前槽位里的语音"
                                    onUse:^{ SLLog(@"CMD audition use"); }
                                 onCancel:^{ SLLog(@"CMD audition cancel"); }
                                  onRetry:^{ SLLog(@"CMD audition retry（无来源，忽略）"); }];
    return YES;
}

#pragma mark - 设置页 ↔ 替换槽 桥

#define kSLKuaishouEnabledKey @"SLEnhanceEnabled"

BOOL SLTTSPageIsEnabled(void) {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    return [d objectForKey:kSLKuaishouEnabledKey] ? [d boolForKey:kSLKuaishouEnabledKey] : YES;
}

BOOL SLTTSPageArm(NSString *audioPath, double duration, NSData *pcm16k, NSString *text) {
    (void)duration;
    (void)pcm16k;
    if (![audioPath isKindOfClass:[NSString class]] || audioPath.length == 0) return NO;
    AWECAAudioReplacer *replacer = [AWECAAudioReplacer shared];
    replacer.replacementAudioPath = audioPath;
    replacer.ttsAudioPath = nil;
    replacer.enabled = YES;
    [replacer saveState];

    [SLVoicePack setOneShotPending:YES];
    [SLVoicePack setArmedSource:SLArmedSourceAI];
    SLFloatPush(SLFloatStateReady);
    SLLog(@"TTS-PAGE armed path=%@ textLen=%lu", audioPath.lastPathComponent, (unsigned long)text.length);

    // v0.1.1：去掉 5 分钟自动过期。快手用户从「合成」到「找到作品→进评论区→录音」
    // 常常超过 5 分钟，且 iOS 后台挂起会让 dispatch_after 延后到回前台瞬间触发，
    // 恰好卡在录音前把装填清掉（日志表现：armed 成功，录音时 armedLocal=0、来源无）。
    // 一次性装填语义改为：用掉才消费、用户主动撤销才清、App 重启才回原声。
    return YES;
}

void SLClearArmedAudio(void) {
    [SLVoicePack disarmArmedAudio];
    SLLog(@"armed audio cleared by UI");
}

void SLPackPrewarm(void) {
    if (![SLVoicePack isEnabled]) return;
    NSDictionary *pack = [SLVoicePack activePack];
    if (!pack) return;
    NSString *path = [SLVoicePack pathOfPack:pack];
    if (!path.length) return;
    double dur = [AWECAUtils audioDurationAtPath:path];
    if (dur <= 0.05) {
        SLLog(@"PACK prewarm 包不可用: %@", path.lastPathComponent);
        return;
    }
    SLLog(@"PACK prewarm ok %@ %.2fs", path.lastPathComponent, dur);
}

static BOOL sSLHookPreview = NO;    // createVoiceAttachmentWithFilePath:duration:
static BOOL sSLHookIconBtn = NO;    // 评论麦克风按钮（快手可选入口）

NSString *SLHookStatusSummary(void) {
    NSMutableArray<NSString *> *list = [NSMutableArray array];
    [list addObject:@"录音器"];
    [list addObject:@"上传管理"];
    if (sSLHookPreview) [list addObject:@"附件替换"];
    if (sSLHookIconBtn) [list addObject:@"录音按钮"];
    return [NSString stringWithFormat:@"已装钩子：%@", [list componentsJoinedByString:@"  "]];
}

NSString *SLRuntimeStateSummary(void) {
    AWECARecordEnhance *enhance = [AWECARecordEnhance shared];
    AWECAAudioReplacer *replacer = [AWECAAudioReplacer shared];
    NSString *slot = replacer.replacementAudioPath;
    unsigned long long sz = 0;
    if (slot.length) {
        sz = [[[NSFileManager defaultManager] attributesOfItemAtPath:slot error:nil][NSFileSize] unsignedLongLongValue];
    }
    NSInteger src = (NSInteger)[SLVoicePack armedSource];
    NSString *srcName = (src == SLArmedSourcePack) ? @"语音包"
                      : (src == SLArmedSourceAI) ? @"AI 语音" : @"无";
    return [NSString stringWithFormat:@"增强 %@ · 替换 %@ · 槽位 %@ · 来源 %@ · %lluKB",
            enhance.enhanceEnabled ? @"开" : @"关",
            replacer.enabled ? @"开" : @"关",
            slot.length ? slot.lastPathComponent : @"空",
            srcName, sz / 1024];
}

#pragma mark - 通用工具

static NSString *AWECAPathFromValue(id v) {
    if ([v isKindOfClass:[NSString class]]) return [(NSString *)v length] ? (NSString *)v : nil;
    if ([v isKindOfClass:[NSURL class]]) return [(NSURL *)v path];
    return nil;
}

// 运行时安全取值：不依赖编译期类型，避免快手私有类签名漂移
static id AWECASafeGet(id obj, NSString *name) {
    if (!obj || !name.length) return nil;
    SEL s = NSSelectorFromString(name);
    if (![obj respondsToSelector:s]) return nil;
    @try {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        return [obj performSelector:s];
#pragma clang diagnostic pop
    } @catch (NSException *e) {
        return nil;
    }
}

// 从 VoiceInfo / IMVoiceInfo 等私有对象里挖出音频路径（KVC 多候选 key）
static NSString *AWECAAudioPathFromInfo(id info) {
    if (!info) return nil;
    NSArray *keys = @[@"audioPath", @"filePath", @"recordFilePath", @"audioFilePath",
                      @"voicePath", @"path", @"url", @"fileURL", @"localPath"];
    for (NSString *k in keys) {
        @try {
            NSString *p = AWECAPathFromValue([info valueForKey:k]);
            if (p.length && [[NSFileManager defaultManager] fileExistsAtPath:p]) return p;
        } @catch (NSException *e) {}
    }
    // 有些结构路径藏在 voiceInfo / attachment 子对象里
    @try {
        id sub = [info valueForKey:@"voiceInfo"];
        if (sub && sub != info) return AWECAAudioPathFromInfo(sub);
    } @catch (NSException *e) {}
    return nil;
}

// 找出实现了某个 selector 的所有类（运行时探测，规避加固导致的类元数据缺失）
static NSArray<Class> *AWECAClassesImplementing(SEL sel, BOOL includeSuper) {
    NSMutableArray *result = [NSMutableArray array];
    int count = objc_getClassList(NULL, 0);
    if (count <= 0) return result;
    Class *classes = (Class *)malloc(sizeof(Class) * count);
    objc_getClassList(classes, count);
    for (int i = 0; i < count; i++) {
        Class c = classes[i];
        Method m = class_getInstanceMethod(c, sel);
        if (!m) continue;
        if (!includeSuper) {
            Class sup = class_getSuperclass(c);
            Method pm = sup ? class_getInstanceMethod(sup, sel) : NULL;
            if (pm && method_getImplementation(pm) == method_getImplementation(m)) continue;
        }
        NSString *name = NSStringFromClass(c);
        if ([name hasPrefix:@"UI"] || [name hasPrefix:@"NS"] || [name hasPrefix:@"__"]) continue;
        [result addObject:c];
    }
    free(classes);
    return result;
}

// 用 block 替换一个 selector 的 IMP（保存原 IMP 供调用）
typedef void (^AWECASwizzleBlock)(id self, SEL sel, ...);
static NSMutableDictionary *gOrigIMP = nil;

static void AWECASwizzleClass(Class cls, SEL sel, IMP newIMP) {
    if (!gOrigIMP) gOrigIMP = [NSMutableDictionary dictionary];
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    NSString *key = [NSString stringWithFormat:@"%@|%@", NSStringFromClass(cls), NSStringFromSelector(sel)];
    if ([gOrigIMP objectForKey:key]) return;   // 已替换
    IMP orig = method_getImplementation(m);
    [gOrigIMP setObject:[NSValue valueWithPointer:orig] forKey:key];
    method_setImplementation(m, newIMP);
    SLLog(@"SWIZZLE %@ %@", NSStringFromClass(cls), NSStringFromSelector(sel));
}

static IMP AWECAGetOrigIMP(Class cls, SEL sel) {
    if (!gOrigIMP) return NULL;
    NSString *selName = NSStringFromSelector(sel);
    NSString *key = [NSString stringWithFormat:@"%@|%@", NSStringFromClass(cls), selName];
    NSValue *v = [gOrigIMP objectForKey:key];
    if (v) return (IMP)[v pointerValue];
    // 兜底：对象可能是 KVO 子类 / Swift 桥接，class 不匹配时按 selector 找任一条
    for (NSString *k in gOrigIMP) {
        if ([k hasSuffix:[NSString stringWithFormat:@"|%@", selName]]) {
            return (IMP)[[gOrigIMP objectForKey:k] pointerValue];
        }
    }
    return NULL;
}

#pragma mark - 评论语音：附件创建入口替换（核心）

// createVoiceAttachmentWithFilePath:duration: 的实现者（运行时探测）
static Class sAttachmentClass = Nil;

// v0.1.5：快手语音消息的秒数来自「用户录了多久」，文件被换成 1 秒的合成音后
// 秒数仍是 5 秒 —— 播放只响 1 秒、上传按 5 秒校验，都像「没换」。
// 拿到写回后的真实时长就改这个字段。
// v0.1.10：快手语音气泡的秒数显示 0，说明这个字段多半是「毫秒」而不是秒。
// 原来一律写秒，双声道修好后音频是 1.3s，写进去 1.3 被当成 1 毫秒 → 显示 0 秒。
// 现在按「原值量级」判单位：原值比秒大两个数量级就是毫秒。
static NSMutableSet *sSLInfoDumped = nil;

static void SLDumpVoiceInfoOnce(id info) {
    if (!info) return;
    if (!sSLInfoDumped) sSLInfoDumped = [NSMutableSet set];
    NSString *cn = NSStringFromClass([info class]);
    if ([sSLInfoDumped containsObject:cn]) return;
    [sSLInfoDumped addObject:cn];
    NSMutableString *body = [NSMutableString string];
    Class cls = [info class];
    unsigned int n = 0;
    Ivar *ivars = class_copyIvarList(cls, &n);
    for (unsigned int i = 0; i < n && i < 40; i++) {
        const char *nm = ivar_getName(ivars[i]);
        if (!nm) continue;
        NSString *key = [NSString stringWithUTF8String:nm];
        id v = nil;
        @try { v = [info valueForKey:key]; } @catch (NSException *e) { v = nil; }
        [body appendFormat:@" %@=%@", key, v ?: @"(nil)"];
    }
    if (ivars) free(ivars);
    SLLog(@"VOICE-INFO %@ %@", cn, body);
}

static void AWECAFixVoiceInfoDuration(id info, double dur) {
    if (!info || dur <= 0.2) return;
    SLDumpVoiceInfoOnce(info);
    NSArray *keys = @[@"duration", @"voiceDuration", @"durationInSeconds", @"durationMs",
                      @"durationInMs", @"audioDuration", @"voiceTime", @"timeLength",
                      @"voiceLength", @"seconds", @"voiceInfoDuration"];
    for (NSString *k in keys) {
        @try {
            id cur = [info valueForKey:k];
            if (!cur) continue;
            double orig = 0;
            @try { orig = [cur doubleValue]; } @catch (NSException *e) { orig = 0; }
            // 原值如果是毫秒级（例如录了 5 秒值 5000），按毫秒写，否则按秒写
            double factor = (orig > dur * 5.0 && orig > 20.0) ? 1000.0 : 1.0;
            double v = dur * factor;
            // 整数型字段（NSInteger / int）就写整数，别塞 1300.5
            NSString *type = @"?";
            @try {
                Ivar iv = class_getInstanceVariable([info class], [[@"_" stringByAppendingString:k] UTF8String]);
                if (!iv) iv = class_getInstanceVariable([info class], [k UTF8String]);
                if (iv) {
                    const char *t = ivar_getTypeEncoding(iv);
                    if (t) {
                        type = [NSString stringWithUTF8String:t];
                        if ((t[0] == 'q' || t[0] == 'Q' || t[0] == 'i' || t[0] == 'I' || t[0] == 'l')) {
                            v = round(v);
                        }
                    }
                }
            } @catch (NSException *e) {}
            [info setValue:@(v) forKey:k];
            SLLog(@"VOICE-DUR %@ orig=%.2f factor=%.0f type=%@ -> %.0f", k, orig, factor, type, v);
        } @catch (NSException *e) {}
    }
}

static void hook_createAttachment(id self, SEL _cmd, NSString *filePath, double duration) {
    NSString *path = AWECAPathFromValue(filePath);
    AWECARecordEnhance *enhance = [AWECARecordEnhance shared];
    AWECAAudioReplacer *replacer = [AWECAAudioReplacer shared];
    BOOL replacedNow = NO;

    if (path.length) {
        SLLog(@"CMT attach path=%@ exists=%d armedLocal=%d replacerOn=%d enh=%d armed=%d",
              path.lastPathComponent,
              (int)[[NSFileManager defaultManager] fileExistsAtPath:path],
              [enhance hasArmedLocalAudio], replacer.enabled,
              enhance.enhanceEnabled, enhance.armed);

        // ① 装填了本地音频（语音包 / 本地文件 / 文字合成）：直接换文件，跑赢上传。
        // 必须在 %orig 之前换——原生随后读该文件建附件并起上传。
        if (![enhance isCancelFresh] && [enhance hasArmedLocalAudio]) {
            BOOL done = [replacer replaceAudioAtPath:path];
            replacedNow = done;
            SLLog(@"CMT attach direct-replace %@ target=%@", done ? @"ok" : @"失败", path.lastPathComponent);
            [enhance consumeArmedLocalAudio];
            SLFloatPushResult(done);
            if (!done) [AWECAUtils showToast:@"替换失败，保留原声"];
        }
        // ② 自动 ASR+TTS：异步流水线，附件已建但内容随后就地覆盖（快手上传稍晚，实测可用）
        else if (![enhance isCancelFresh] && [enhance shouldRunForCommentRecording]) {
            SLFloatPush(SLFloatStateSynthesizing);
            [enhance beginIfNeededAtPath:path];
        }
        // ③ 流水线合成结果兜底替换（脏槽由 shouldSkipStickyReplaceForPath 拦掉）
        else if (![enhance shouldSkipStickyReplaceForPath:path] && [enhance hasArmedLocalAudio]) {
            BOOL done = [replacer replaceAudioAtPath:path];
            SLLog(@"CMT attach sticky-replace %@", done ? @"ok" : @"失败");
            SLFloatPushResult(done);
        } else {
            SLFloatPush(SLFloatStateIdle);
        }
    }

    // 每个类调自己的原实现（多类实现同一 selector 时不能共用全局 orig）
    IMP orig = AWECAGetOrigIMP([self class], _cmd);
    if (!orig) orig = AWECAGetOrigIMP(sAttachmentClass, _cmd);
    double sendDuration = duration;
    if (replacedNow && replacer.lastWrittenDuration > 0.2) {
        sendDuration = replacer.lastWrittenDuration;
        SLLog(@"CMT attach duration %.2f -> %.2f", duration, sendDuration);
    }
    if (orig) ((void (*)(id, SEL, id, double))orig)(self, _cmd, filePath, sendDuration);
}

static void setupAttachmentHook(void) {
    SEL sel = @selector(createVoiceAttachmentWithFilePath:duration:);
    NSArray *classes = AWECAClassesImplementing(sel, NO);
    if (classes.count == 0) {
        SLLog(@"HOOK 附件替换：找不到 createVoiceAttachmentWithFilePath:duration: 的实现类");
        return;
    }
    for (Class c in classes) {
        Method m = class_getInstanceMethod(c, sel);
        if (m) {
            AWECASwizzleClass(c, sel, (IMP)hook_createAttachment);
            if (!sAttachmentClass) sAttachmentClass = c;
            sSLHookPreview = YES;
            SLLog(@"HOOK 附件替换 ok -> %@", NSStringFromClass(c));
        }
    }
}

#pragma mark - 评论语音：录音状态（delegate 回调）

// voiceCommentRecorderDidFinishWithVoiceInfo: 录音完成，voiceInfo 已带落盘路径
// 完成时立即处理替换/合成，让球状态与附件创建同步，不必等 createVoiceAttachment。
static void hook_voiceDidFinish(id self, SEL _cmd, id voiceInfo) {
    NSString *path = AWECAAudioPathFromInfo(voiceInfo);
    AWECARecordEnhance *enhance = [AWECARecordEnhance shared];
    if (path.length) {
        SLLog(@"CMT didFinish path=%@ armedLocal=%d enh=%d cancel=%d",
              path.lastPathComponent, [enhance hasArmedLocalAudio],
              enhance.enhanceEnabled, enhance.cancelledTake);
        if (![enhance isCancelFresh] && [enhance hasArmedLocalAudio]) {
            AWECAAudioReplacer *r = [AWECAAudioReplacer shared];
            BOOL done = [r replaceAudioAtPath:path];
            [enhance consumeArmedLocalAudio];
            SLFloatPushResult(done);
            SLLog(@"CMT didFinish replace %@", done ? @"ok" : @"失败");
            if (done) AWECAFixVoiceInfoDuration(voiceInfo, r.lastWrittenDuration);
        } else if (![enhance isCancelFresh] && [enhance shouldRunForCommentRecording]) {
            SLFloatPush(SLFloatStateSynthesizing);
            [enhance beginIfNeededAtPath:path];
        } else {
            SLFloatPush(SLFloatStateIdle);
        }
    }
    IMP orig = AWECAGetOrigIMP([self class], _cmd);
    if (orig) ((void (*)(id, SEL, id))orig)(self, _cmd, voiceInfo);
}

static void hook_voiceDidStop(id self, SEL _cmd, id voiceInfo) {
    NSString *path = AWECAAudioPathFromInfo(voiceInfo);
    AWECARecordEnhance *enhance = [AWECARecordEnhance shared];
    if (path.length) {
        SLLog(@"CMT didStop path=%@ armedLocal=%d enh=%d", path.lastPathComponent,
              [enhance hasArmedLocalAudio], enhance.enhanceEnabled);
        // 装填了本地音频：在 VoiceInfo 落地前就地替换，双保险
        if (![enhance isCancelFresh] && [enhance hasArmedLocalAudio]) {
            AWECAAudioReplacer *r = [AWECAAudioReplacer shared];
            BOOL done = [r replaceAudioAtPath:path];
            [enhance consumeArmedLocalAudio];
            SLFloatPushResult(done);
            SLLog(@"CMT didStop replace %@", done ? @"ok" : @"失败");
            if (done) AWECAFixVoiceInfoDuration(voiceInfo, r.lastWrittenDuration);
        } else if (![enhance isCancelFresh] && [enhance shouldRunForCommentRecording]) {
            SLFloatPush(SLFloatStateSynthesizing);
            [enhance beginIfNeededAtPath:path];
        }
    }
    IMP orig = AWECAGetOrigIMP([self class], _cmd);
    if (orig) ((void (*)(id, SEL, id))orig)(self, _cmd, voiceInfo);
}

static void setupCommentRecordHook(void) {
    NSArray *sels = @[@"voiceCommentRecorderDidFinishWithVoiceInfo:",
                      @"commentVoiceRecorderDidStopRecordingWithVoiceInfo:"];
    for (NSString *name in sels) {
        SEL sel = NSSelectorFromString(name);
        NSArray *classes = AWECAClassesImplementing(sel, NO);
        IMP imp = (IMP)([name containsString:@"DidStop"] ? hook_voiceDidStop : hook_voiceDidFinish);
        for (Class c in classes) {
            AWECASwizzleClass(c, sel, imp);
            SLLog(@"SWIZZLE comment %@ -> %@", name, NSStringFromClass(c));
        }
    }
    // 录音开始（无参）：推红球
    SEL startSel = @selector(voiceCommentPanelDidStartRecording);
    for (Class c in AWECAClassesImplementing(startSel, NO)) {
        Method m = class_getInstanceMethod(c, startSel);
        IMP orig = method_getImplementation(m);
        NSString *key = [NSString stringWithFormat:@"%@|%@", NSStringFromClass(c), NSStringFromSelector(startSel)];
        if (!gOrigIMP) gOrigIMP = [NSMutableDictionary dictionary];
        if ([gOrigIMP objectForKey:key]) continue;
        [gOrigIMP setObject:[NSValue valueWithPointer:orig] forKey:key];
        method_setImplementation(m, imp_implementationWithBlock(^(id s){
            [[AWECARecordEnhance shared] markCommentTakeStarted];
            SLFloatPush(SLFloatStateRecording);
            IMP o = AWECAGetOrigIMP([s class], startSel);
            if (o) ((void (*)(id, SEL))o)(s, startSel);
        }));
        SLLog(@"SWIZZLE start -> %@", NSStringFromClass(c));
    }
    // 录音倒计时（带 1 参）：推红球
    SEL countSel = NSSelectorFromString(@"voiceCommentRecorderDidEnterCountdown:");
    for (Class c in AWECAClassesImplementing(countSel, NO)) {
        Method m = class_getInstanceMethod(c, countSel);
        IMP orig = method_getImplementation(m);
        NSString *key = [NSString stringWithFormat:@"%@|%@", NSStringFromClass(c), NSStringFromSelector(countSel)];
        if (!gOrigIMP) gOrigIMP = [NSMutableDictionary dictionary];
        if ([gOrigIMP objectForKey:key]) continue;
        [gOrigIMP setObject:[NSValue valueWithPointer:orig] forKey:key];
        method_setImplementation(m, imp_implementationWithBlock(^(id s, id v){
            [[AWECARecordEnhance shared] markCommentTakeStarted];
            SLFloatPush(SLFloatStateRecording);
            IMP o = AWECAGetOrigIMP([s class], countSel);
            if (o) ((void (*)(id, SEL, id))o)(s, countSel, v);
        }));
        SLLog(@"SWIZZLE countdown -> %@", NSStringFromClass(c));
    }
    // 带 1 个参数的取消回调
    NSArray *cancelSels1 = @[@"voiceCommentRecorderDidCancelWithError:"];
    for (NSString *name in cancelSels1) {
        SEL sel = NSSelectorFromString(name);
        for (Class c in AWECAClassesImplementing(sel, NO)) {
            Method m = class_getInstanceMethod(c, sel);
            IMP orig = method_getImplementation(m);
            NSString *key = [NSString stringWithFormat:@"%@|%@", NSStringFromClass(c), name];
            if (!gOrigIMP) gOrigIMP = [NSMutableDictionary dictionary];
            if ([gOrigIMP objectForKey:key]) continue;
            [gOrigIMP setObject:[NSValue valueWithPointer:orig] forKey:key];
            method_setImplementation(m, imp_implementationWithBlock(^(id s, id err){
                [[AWECARecordEnhance shared] markCommentTakeCancelled];
                SLFloatPush(SLFloatStateIdle);
                IMP o = AWECAGetOrigIMP([s class], sel);
                if (o) ((void (*)(id, SEL, id))o)(s, sel, err);
            }));
            SLLog(@"SWIZZLE cancel %@ -> %@", name, NSStringFromClass(c));
        }
    }
    // 无参数取消回调
    NSArray *cancelSels0 = @[@"voiceCommentPanelDidStopRecording"];
    for (NSString *name in cancelSels0) {
        SEL sel = NSSelectorFromString(name);
        for (Class c in AWECAClassesImplementing(sel, NO)) {
            Method m = class_getInstanceMethod(c, sel);
            IMP orig = method_getImplementation(m);
            NSString *key = [NSString stringWithFormat:@"%@|%@", NSStringFromClass(c), name];
            if (!gOrigIMP) gOrigIMP = [NSMutableDictionary dictionary];
            if ([gOrigIMP objectForKey:key]) continue;
            [gOrigIMP setObject:[NSValue valueWithPointer:orig] forKey:key];
            method_setImplementation(m, imp_implementationWithBlock(^(id s){
                // v0.1.22：这个是「面板停止录音」，正常松手也会走，绝不能当取消 ——
                // 原来在这里置 cancelledTake，正常一条录音也会被判成取消，替换就随机失效。
                SLLog(@"CMT 面板停止录音（正常收尾，不置取消标记）");
                IMP o = AWECAGetOrigIMP([s class], sel);
                if (o) ((void (*)(id, SEL))o)(s, sel);
            }));
            SLLog(@"SWIZZLE cancel %@ -> %@", name, NSStringFromClass(c));
        }
    }
}

#pragma mark - 私聊语音

// 私聊终局：imVoiceRecorder:didStopRecordingWithIMVoiceInfo:  id self, SEL, id recorder, id info
static void hook_imDidStop(id self, SEL _cmd, id recorder, id info) {
    AWECARecordEnhance *enhance = [AWECARecordEnhance shared];
    NSString *path = AWECAAudioPathFromInfo(info);
    if (!path.length) path = AWECAPathFromValue(AWECASafeGet(recorder, @"url"));
    SLLog(@"IM didStop path=%@", path.lastPathComponent);

    // v0.1.20：私聊「录音转语音」（自动 ASR+TTS）整个功能删掉 —— 快手私聊松手即发，
    // 合成永远赶不上发送窗口，用户要的是「只发一条合成音」，做不到就不保留半成品体验。
    // 这里只留「槽位装填」（语音包 / 口令合成音）的就地替换。

    // 装填本地音频：私聊发送点即唯一替换处，就地覆盖后放行原生发送
    if (path.length && [enhance hasArmedLocalAudio]) {
        AWECAAudioReplacer *r = [AWECAAudioReplacer shared];
        BOOL done = [r replaceAudioAtPath:path];
        [enhance consumeArmedLocalAudio];
        SLFloatPushResult(done);
        SLLog(@"IM 直替换 %@ path=%@ dur=%.2f", done ? @"ok" : @"失败", path.lastPathComponent, r.lastWrittenDuration);
        if (done) AWECAFixVoiceInfoDuration(info, r.lastWrittenDuration);
    }
    IMP orig = AWECAGetOrigIMP([self class], _cmd);
    if (orig) ((void (*)(id, SEL, id, id))orig)(self, _cmd, recorder, info);
}

static void setupIMRecordHook(void) {
    SEL sel = @selector(imVoiceRecorder:didStopRecordingWithIMVoiceInfo:);
    for (Class c in AWECAClassesImplementing(sel, NO)) {
        if (!gOrigIMP) gOrigIMP = [NSMutableDictionary dictionary];
        Method m = class_getInstanceMethod(c, sel);
        IMP orig = method_getImplementation(m);
        NSString *key = [NSString stringWithFormat:@"%@|%@", NSStringFromClass(c), NSStringFromSelector(sel)];
        if ([gOrigIMP objectForKey:key]) continue;
        [gOrigIMP setObject:[NSValue valueWithPointer:orig] forKey:key];
        method_setImplementation(m, (IMP)hook_imDidStop);
        SLLog(@"SWIZZLE IM %@", NSStringFromClass(c));
    }
}


#pragma mark - v0.1.26 访客上报探针（只记录，不拦截）

// 上一版失败的原因有两个，这次都堵上：
// 1) 启动时 dump 出来的几百行方法名把 512KB 的日志窗口挤掉了（日志会自动截断），
//    等用户回传时只剩末尾几十行，dump 早被转没了；
// 2) 快手是懒加载，真正相关类要等「主页」打开才可用，启动扫的时候可能还是空的。
// 这一版：扫描/ dump 延迟到「进入别人主页」那一刻触发，且每行内容截断，
// dump 只做一次，保证留在回传日志的末尾。

static BOOL gSLProbeDumped = NO;

static NSString *SLProbeClip(NSString *s, NSUInteger max) {
    if (s.length <= max) return s;
    return [[s substringToIndex:max] stringByAppendingString:@"...(截断)"];
}

static void SLProbeDumpMethods(NSString *clsName) {
    Class cls = NSClassFromString(clsName);
    if (!cls) { SLLog(@"VISIT 探针：类不存在 %@", clsName); return; }
    NSMutableArray<NSString *> *inst = [NSMutableArray array];
    NSMutableArray<NSString *> *clsm = [NSMutableArray array];
    unsigned int n = 0;
    Method *ms = class_copyMethodList(cls, &n);
    for (unsigned int i = 0; i < n; i++) {
        NSString *sel = NSStringFromSelector(method_getName(ms[i]));
        if (sel.length) [inst addObject:sel];
    }
    free(ms);
    Class meta = object_getClass(cls);
    ms = class_copyMethodList(meta, &n);
    for (unsigned int i = 0; i < n; i++) {
        NSString *sel = NSStringFromSelector(method_getName(ms[i]));
        if (sel.length) [clsm addObject:sel];
    }
    free(ms);
    SLLog(@"VISIT 类 %@ 实例 %lu：%@", clsName, (unsigned long)inst.count,
          SLProbeClip([inst componentsJoinedByString:@", "], 3000));
    SLLog(@"VISIT 类 %@ 类 %lu：%@", clsName, (unsigned long)clsm.count,
          SLProbeClip([clsm componentsJoinedByString:@", "], 2000));
}

// v0.1.28：上一版两个坑都堵掉：
// 1) 筛查按类名顺序跑，KSLive* 数量最多，200 行上限一到，KNS/Profile 那些关键类全被跳过；
// 2) 真正的主页 VC（KSUserProfileViewController）在扫描那一刻还没进类列表，dump 没覆盖到。
// 现在改成「白名单直取（NSClassFromString）+ 整份 dump」，其余类只留类名跟访客/主页/账号
// 相关的，并把直播/评论/礼物这些无关前缀先排掉。

static NSArray<NSString *> *SLProbeFocusClasses(void) {
    return @[@"KSUserProfileViewController", @"KSUserProfileContainer",
             @"KSKNSVisitDetailPackage", @"KSKNSBatchVisitDetailPackage",
             @"KSKNSVisitDetailPackageCompanion", @"KSKNSBatchVisitDetailPackageCompanion",
             @"KSProfileVisitorInfo", @"KSIMVisitedRecordHelper",
             @"KSGUVisitorManager", @"KSFriendTabVisitorRequest",
             @"KSProfileClosedVisitorConfig", @"KSAccountVisitorInterceptItem",
             @"KSUVisitDetailPackage", @"KSUBatchVisitDetailPackage",
             @"KSUProfilePackage", @"KSUProfileActionDetailPackage"];
}

static BOOL SLProbeSelectorLooksHot(NSString *sel) {
    NSString *l = sel.lowercaseString;
    return [l containsString:@"visit"] || [l containsString:@"report"] ||
           [l containsString:@"record"] || [l containsString:@"track"] ||
           [l containsString:@"profile"] || [l containsString:@"expose"];
}

static BOOL SLProbeDumpHotSelectors(NSString *clsName, Class cls) {
    NSMutableArray<NSString *> *hits = [NSMutableArray array];
    unsigned int n = 0;
    Method *ms = class_copyMethodList(cls, &n);
    for (unsigned int i = 0; i < n; i++) {
        NSString *sel = NSStringFromSelector(method_getName(ms[i]));
        if (sel.length && SLProbeSelectorLooksHot(sel)) [hits addObject:sel];
    }
    free(ms);
    Class meta = object_getClass(cls);
    ms = class_copyMethodList(meta, &n);
    for (unsigned int i = 0; i < n; i++) {
        NSString *sel = NSStringFromSelector(method_getName(ms[i]));
        if (sel.length && SLProbeSelectorLooksHot(sel)) [hits addObject:[@"+" stringByAppendingString:sel]];
    }
    free(ms);
    if (!hits.count) return NO;
    SLLog(@"VISIT 命中 %@ (%lu)：%@", clsName, (unsigned long)hits.count,
          SLProbeClip([hits componentsJoinedByString:@", "], 1600));
    return YES;
}

// 跟访客/主页有关的类名才筛方法；直播、评论、礼物一律不看不打
static BOOL SLProbeClassWorthScanning(NSString *name) {
    NSString *l = name.lowercaseString;
    if ([l hasPrefix:@"kslive"] || [l hasPrefix:@"kssllive"]) return NO;
    if ([l containsString:@"gift"] || [l containsString:@"beauty"] || [l containsString:@"beautify"]) return NO;
    if ([l containsString:@"visit"] || [l containsString:@"visitor"]) return YES;
    if ([l containsString:@"profile"] || [l containsString:@"userdetail"]) return YES;
    if ([l containsString:@"account"] && [l containsString:@"intercept"]) return YES;
    return NO;
}

static void SLProbeVisitScan(void) {
    @autoreleasepool {
        // 第一优先：白名单直取，整份 dump（不依赖类列表快照，页面刚起来也能拿到）
        NSArray *focus = SLProbeFocusClasses();
        SLLog(@"VISIT 白名单 dump：%@", [focus componentsJoinedByString:@", "]);
        for (NSString *c in focus) SLProbeDumpMethods(c);

        // 第二优先：名字跟访客/主页相关的类，只打关键方法名
        int count = objc_getClassList(NULL, 0);
        if (count <= 0) return;
        Class *classes = (Class *)malloc(sizeof(Class) * (NSUInteger)count);
        if (!classes) return;
        count = objc_getClassList(classes, count);
        NSMutableArray<NSString *> *cands = [NSMutableArray array];
        for (int i = 0; i < count; i++) {
            NSString *name = NSStringFromClass(classes[i]);
            if (!name.length) continue;
            BOOL ks = [name hasPrefix:@"KS"] || [name hasPrefix:@"AWE"] || [name hasPrefix:@"KNS"];
            if (!ks) continue;
            if ([focus containsObject:name]) continue;      // 上面已经 dump 过
            if (!SLProbeClassWorthScanning(name)) continue;
            [cands addObject:name];
        }
        free(classes);

        SLLog(@"VISIT 待筛类 %lu 个：%@", (unsigned long)cands.count,
              [cands componentsJoinedByString:@", "]);
        NSInteger printed = 0;
        for (NSString *c in cands) {
            Class cls = NSClassFromString(c);
            if (!cls) continue;
            if (SLProbeDumpHotSelectors(c, cls)) {
                if (++printed >= 120) { SLLog(@"VISIT 命中行达上限 120，剩下的跳过"); break; }
            }
        }
        SLLog(@"VISIT 方法名筛查结束");
    }
}

// 一进主页就 dump：此时类一定已经加载好，dump 也会落在回传日志末尾
static void SLProbeInstallProfileHook(void) {
    static BOOL installed = NO;
    if (installed) return;
    installed = YES;
    Class vc = [UIViewController class];
    SEL sel = @selector(viewDidAppear:);
    Method m = class_getInstanceMethod(vc, sel);
    if (!m) { SLLog(@"VISIT 主页钩子：UIViewController 上没找到 viewDidAppear:"); return; }
    IMP orig = method_getImplementation(m);
    method_setImplementation(m, imp_implementationWithBlock(^(id self_, BOOL animated) {
        @try {
            NSString *n = NSStringFromClass([self_ class]);
            NSString *l = n.lowercaseString;
            // Swift 类的名字是 _TtC<模块>... 前缀，不能只认 KS/AWE；系统 UI 类用前缀排掉
            BOOL systemish = [n hasPrefix:@"UI"] || [n hasPrefix:@"_UI"] || [n hasPrefix:@"WK"] || [n hasPrefix:@"SF"];
            if (!systemish && ([l containsString:@"profile"] || [l containsString:@"userpage"] ||
                               [l containsString:@"homepage"] || [l containsString:@"visitor"] ||
                               [l containsString:@"personal"])) {
                SLLog(@"VISIT 界面出现 %@", n);
                if (!gSLProbeDumped) {
                    gSLProbeDumped = YES;
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)),
                                   dispatch_get_main_queue(), ^{
                        @try { SLProbeVisitScan(); } @catch (NSException *e) { SLLog(@"VISIT 扫描失败: %@", e); }
                    });
                }
            }
        } @catch (NSException *e) {}
        ((void (*)(id, SEL, BOOL))orig)(self_, sel, animated);
    }));
    SLLog(@"VISIT 已挂 UIViewController.viewDidAppear:（进主页时触发 dump）");
}

// v0.1.29：从 v0.1.28 的 dump 里锁定了两个可疑入口：
//   - KSUserProfileViewController -logValidVisitIfNeed / -logUpdatesCellItemValidVisit
//   - KSKNSVisitDetailPackage(initWithClientTimestamp:url:) / KSKNSBatchVisitDetailPackage
// 前者是主页 VC 自己的「有效访问」记录，后者是 (url, 时间戳) 的访问明细包（服务端靠它算访客）。
// 这一版先做两件事：把调用点全部记下来；开关打开时把 log* 那两个直接掐掉，看 KNS 包还发不发。

// ---- v0.1.31：泛化闸门 ----
// 上一版证明两个 log* 与 KSKNS 包都不是真正上报点；这一版改成「按类名+方法名泛化拦截」：
// 凡是类名带 Visit/Visitor 或属于 KSSocialLog 家族，把里面签名为 void、名字含 visit 的方法
// 统一套一个闸门：开关打开时直接不执行原实现。另外把 KSUProfilePackage 的 visitedUid 打 0。

static BOOL SLVisitStealthOn(void);
static NSInteger gSLVisitStackBudget = 3;

static void SLVisitLogStack(NSString *tag) {
    if (gSLVisitStackBudget <= 0) return;
    gSLVisitStackBudget--;
    NSArray<NSString *> *st = [NSThread callStackSymbols];
    NSUInteger n = MIN((NSUInteger)8, st.count);
    for (NSUInteger i = 1; i < n; i++) SLLog(@"VISIT 栈 %@ [%lu] %@", tag, (unsigned long)i, st[i]);
}

static BOOL SLVisitStealthOn(void) {
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"SLVisitStealth"];
}

static void SLVisitStealthInstall(void) {
    static BOOL done = NO;
    if (done) return;
    done = YES;

    Class vc = NSClassFromString(@"KSUserProfileViewController");
    NSArray<NSString *> *logSels = @[@"logValidVisitIfNeed", @"logUpdatesCellItemValidVisit"];
    for (NSString *selName in logSels) {
        SEL sel = NSSelectorFromString(selName);
        Method m = vc ? class_getInstanceMethod(vc, sel) : NULL;
        if (!m) { SLLog(@"VISIT 隐身：没找到 -%@", selName); continue; }
        IMP orig = method_getImplementation(m);
        method_setImplementation(m, imp_implementationWithBlock(^(id self_) {
            BOOL stealth = SLVisitStealthOn();
            SLLog(@"VISIT 调用 -%@（隐身=%@）", selName, stealth ? @"开" : @"关");
            if (stealth) return;                       // 隐身：不执行原实现
            ((void (*)(id, SEL))orig)(self_, sel);
        }));
        SLLog(@"VISIT 隐身：已挂 -%@", selName);
    }

    // 只看不改：visit 明细包被创建时把 url 与时间戳记下来
    static NSInteger knsBudget = 80;
    Class pkg = NSClassFromString(@"KSKNSVisitDetailPackage");
    SEL initSel = NSSelectorFromString(@"initWithClientTimestamp:url:");
    Method m2 = pkg ? class_getInstanceMethod(pkg, initSel) : NULL;
    if (m2) {
        IMP orig2 = method_getImplementation(m2);
        method_setImplementation(m2, imp_implementationWithBlock(^id(id self_, long long ts, id url) {
            if (knsBudget > 0) {
                knsBudget--;
                SLLog(@"VISIT 明细包 ts=%lld url=%@", ts,
                      [url isKindOfClass:[NSString class]] ? url : NSStringFromClass([url class]));
            }
            return ((id (*)(id, SEL, long long, id))orig2)(self_, initSel, ts, url);
        }));
        SLLog(@"VISIT 隐身：已挂 KSKNSVisitDetailPackage.init");
    } else {
        SLLog(@"VISIT 隐身：没找到 KSKNSVisitDetailPackage.initWithClientTimestamp:url:");
    }

    Class batch = NSClassFromString(@"KSKNSBatchVisitDetailPackage");
    SEL bsel = NSSelectorFromString(@"initWithVisitDetailPackage:");
    Method m3 = batch ? class_getInstanceMethod(batch, bsel) : NULL;
    if (m3) {
        IMP orig3 = method_getImplementation(m3);
        method_setImplementation(m3, imp_implementationWithBlock(^id(id self_, id arr) {
            if (knsBudget > 0) {
                knsBudget--;
                NSUInteger n = [arr respondsToSelector:@selector(count)] ? [arr count] : 0;
                SLLog(@"VISIT 批量包 条数=%lu 隐身=%@", (unsigned long)n, (NSString *)(SLVisitStealthOn() ? @"开" : @"关"));
            }
            return ((id (*)(id, SEL, id))orig3)(self_, bsel, arr);
        }));
        SLLog(@"VISIT 隐身：已挂 KSKNSBatchVisitDetailPackage.init");
    } else {
        SLLog(@"VISIT 隐身：没找到 KSKNSBatchVisitDetailPackage.initWithVisitDetailPackage:");
    }

    // v0.1.32：撤掉泛化闸门（v0.1.31 用它直接闪退，5 个 id 参数转发会把带 double/struct
    // 参数的 visit 方法调坏）。只保留最确定的一个点。
    // 4) KSUProfilePackage 的 visitedUid：这是 KNS 包（走自有 socket，不走 NSURLSession，
    //    所以上一版在 URL 层永远看不到）。隐身时把它打成 0，服务端就认不出「谁在访问」。
    {
        Class upp = NSClassFromString(@"KSUProfilePackage");
        SEL usel = NSSelectorFromString(@"setVisitedUid:");
        Method um = upp ? class_getInstanceMethod(upp, usel) : NULL;
        if (um) {
            // v0.1.33：上一版把参数当 long long 读，日志里打印出一串 5.4e9 的指针垃圾，
            // 说明这个 setter 的真实参数不是整数类型（大概率是 double/float 的 proto 字段）。
            // 参数类型从 method signature 里取，按类型分别挂，才能真正把 0 写进去。
            char argType = 'Q';
            NSMethodSignature *sig = upp ? [upp instanceMethodSignatureForSelector:usel] : nil;
            if (sig && sig.numberOfArguments > 2) argType = [sig getArgumentTypeAtIndex:2][0];
            SLLog(@"VISIT 隐身：setVisitedUid 参数类型=%c", argType);
            IMP uorig = method_getImplementation(um);
            if (argType == 'd') {
                method_setImplementation(um, imp_implementationWithBlock(^void(id self_, double uid) {
                    BOOL stealth = NO;
                    @try { stealth = SLVisitStealthOn(); } @catch (NSException *e) { stealth = NO; }
                    SLLog(@"VISIT KSUProfilePackage visitedUid=%.0f 隐身=%@", uid, (NSString *)(stealth ? @"开" : @"关"));
                    SLVisitLogStack(@"setVisitedUid");
                    ((void (*)(id, SEL, double))uorig)(self_, usel, stealth ? 0.0 : uid);
                }));
            } else if (argType == 'f') {
                method_setImplementation(um, imp_implementationWithBlock(^void(id self_, float uid) {
                    BOOL stealth = NO;
                    @try { stealth = SLVisitStealthOn(); } @catch (NSException *e) { stealth = NO; }
                    SLLog(@"VISIT KSUProfilePackage visitedUid=%.0f 隐身=%@", (double)uid, (NSString *)(stealth ? @"开" : @"关"));
                    SLVisitLogStack(@"setVisitedUid");
                    ((void (*)(id, SEL, float))uorig)(self_, usel, stealth ? 0.0f : uid);
                }));
            } else {
                method_setImplementation(um, imp_implementationWithBlock(^void(id self_, long long uid) {
                    BOOL stealth = NO;
                    @try { stealth = SLVisitStealthOn(); } @catch (NSException *e) { stealth = NO; }
                    SLLog(@"VISIT KSUProfilePackage visitedUid=%lld 隐身=%@", uid, (NSString *)(stealth ? @"开" : @"关"));
                    SLVisitLogStack(@"setVisitedUid");
                    ((void (*)(id, SEL, long long))uorig)(self_, usel, stealth ? (long long)0 : uid);
                }));
            }
            SLLog(@"VISIT 隐身：已挂 KSUProfilePackage.setVisitedUid");
        } else {
            SLLog(@"VISIT 隐身：没找到 KSUProfilePackage.setVisitedUid:");
        }
    }

    // v0.1.33：探一下 KNS 侧的访客包到底有没有在进主页时被创建（descriptor 是 proto 类的入口）
    {
        static NSInteger descBudget = 6;
        NSArray<NSString *> *descClasses = @[@"KSUBatchVisitDetailPackage", @"KSUVisitDetailPackage",
                                            @"KSUProfilePackage", @"KSKNSBatchVisitDetailPackage"];
        for (NSString *cn in descClasses) {
            Class c = NSClassFromString(cn);
            SEL dsel = NSSelectorFromString(@"descriptor");
            Method dm = c ? class_getClassMethod(c, dsel) : NULL;
            if (!dm) { SLLog(@"VISIT 探针：%@ 没有 +descriptor", cn); continue; }
            IMP dorig = method_getImplementation(dm);
            NSString *clsName = cn;
            method_setImplementation(dm, imp_implementationWithBlock(^id(id self_) {
                if (descBudget > 0) {
                    descBudget--;
                    SLLog(@"VISIT descriptor %@ 隐身=%@", clsName, (NSString *)(SLVisitStealthOn() ? @"开" : @"关"));
                    SLVisitLogStack([@"descriptor " stringByAppendingString:clsName]);
                }
                return ((id (*)(id, SEL))dorig)(self_, dsel);
            }));
            SLLog(@"VISIT 探针：已挂 %@.descriptor", cn);
        }
    }
}

// 记录快手域名的请求（不带 query），POST 顺带记 body 长度，便于分辨「浏览」和「上报」
static void SLProbeInstallURLHook(void) {
    static BOOL installed = NO;
    if (installed) return;
    installed = YES;
    static NSInteger budget = 200;

    Class cls = [NSURLSession class];
    SEL s1 = @selector(dataTaskWithRequest:completionHandler:);
    Method m1 = class_getInstanceMethod(cls, s1);
    if (m1) {
        IMP orig = method_getImplementation(m1);
        method_setImplementation(m1, imp_implementationWithBlock(^id(id s, NSURLRequest *req, id handler) {
            @try {
                NSString *host = req.URL.host.lowercaseString;
                if (budget > 0 && ([host containsString:@"kuaishou"] || [host containsString:@"gifshow"] ||
                                   [host containsString:@"kwai"])) {
                    budget--;
                    id body = req.HTTPBody;
                    SLLog(@"VISIT 请求 %@ %@%@ body=%lu", req.HTTPMethod ?: @"?",
                          host, req.URL.path ?: @"/", (unsigned long)([body isKindOfClass:[NSData class]] ? [body length] : 0));
                }
            } @catch (NSException *e) {}
            return ((id (*)(id, SEL, id, id))orig)(s, s1, req, handler);
        }));
        SLLog(@"VISIT 已挂 dataTaskWithRequest:completionHandler:");
    }

    SEL s2 = @selector(uploadTaskWithRequest:fromData:completionHandler:);
    Method m2 = class_getInstanceMethod(cls, s2);
    if (m2) {
        IMP orig = method_getImplementation(m2);
        method_setImplementation(m2, imp_implementationWithBlock(^id(id s, NSURLRequest *req, NSData *data, id handler) {
            @try {
                NSString *host = req.URL.host.lowercaseString;
                if (budget > 0 && ([host containsString:@"kuaishou"] || [host containsString:@"gifshow"] ||
                                   [host containsString:@"kwai"])) {
                    budget--;
                    SLLog(@"VISIT 上传 %@ %@%@ body=%lu", req.HTTPMethod ?: @"?",
                          host, req.URL.path ?: @"/", (unsigned long)data.length);
                }
            } @catch (NSException *e) {}
            return ((id (*)(id, SEL, id, id, id))orig)(s, s2, req, data, handler);
        }));
        SLLog(@"VISIT 已挂 uploadTaskWithRequest:fromData:completionHandler:");
    }
}

#pragma mark - 装配入口

// 可重复装配所有运行时 swizzle：每个装配点按 class|selector 去重，
// 冷启动早期没找到的类可在 didFinishLaunching 后补装。
static void SLInstallAllSwizzles(void) {
    setupAttachmentHook();
    setupCommentRecordHook();
    setupIMRecordHook();
}

%ctor {
    @autoreleasepool {
        // v0.1.3：第一件事先落一行「我进来了」。
        // 以前这条日志排在所有装配之后，一旦前面某步抛异常，日志里连「dylib 有没有
        // 被加载」都看不出来，只能靠猜。
        // v0.1.14：最早一步把 prefs.json 灌回 NSUserDefaults ——
        // 快手的 defaults 重启即清零，不先恢复后面所有开关/凭证都是默认值。
        @try { SLPrefsInstall(); } @catch (NSException *e) {
            SLLog(@"PREFS 安装失败: %@", e);
        }

        SLLog(@"==== 声临·快手版 v0.1.33 loading into %@ ====",
              [[NSBundle mainBundle] bundleIdentifier] ?: @"(nil)");

        // 悬浮球最优先起来：它是唯一入口，坏在别的装配后面就永远看不到。
        // 独立浮窗不依赖 App 自己的窗口，所以这里早于任何 swizzle 是安全的。
        @try { SLStartEntryWatcher(); } @catch (NSException *e) {
            SLLog(@"悬浮球装配失败: %@", e);
        }

        @try { [AWECAUtils ensureDirectoriesExist]; } @catch (NSException *e) {
            SLLog(@"目录准备失败: %@", e);
        }
        @try { [AWECAAudioReplacer shared]; } @catch (NSException *e) {
            SLLog(@"替换器初始化失败: %@", e);
        }
        @try { [AWECARecordEnhance shared]; } @catch (NSException *e) {
            SLLog(@"录音增强初始化失败: %@", e);
        }

        // 冷启动早期先装一次；快手 Swift/KMP 类可能懒加载，
        // 再在 didFinishLaunching 补一次（内部幂等，重复无害）。
        @try { SLInstallAllSwizzles(); } @catch (NSException *e) {
            SLLog(@"钩子装配失败: %@", e);
        }
        // v0.1.25：访客上报探针（只记录）
        @try { SLProbeInstallURLHook(); } @catch (NSException *e) { SLLog(@"VISIT 钩子失败: %@", e); }
        @try { SLProbeInstallProfileHook(); } @catch (NSException *e) { SLLog(@"VISIT 主页钩子失败: %@", e); }
        @try { SLVisitStealthInstall(); } @catch (NSException *e) { SLLog(@"VISIT 隐身钩子失败: %@", e); }
        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidFinishLaunchingNotification
            object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                @try { SLInstallAllSwizzles(); } @catch (NSException *e) {
                    SLLog(@"钩子补装失败: %@", e);
                }
            });
        }];
        @try { AWECASetupCommentHeaderButton(); } @catch (NSException *e) {
            SLLog(@"评论顶栏按钮装配失败: %@", e);
        }

        SLLog(@"log file = %@", [SLLog filePath] ?: @"(不可写)");
        SLLog(@"bundle container = %@", [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject]);
        @try { SLBallCommandStart(); } @catch (NSException *e) {
            SLLog(@"#ball 口令装配失败: %@", e);
        }
        @try { SLWatchOnceStart(); } @catch (NSException *e) {
            SLLog(@"相册闪图装配失败: %@", e);
        }
        @try { SLProfileStart(); } @catch (NSException *e) {
            SLLog(@"主页伪装装配失败: %@", e);
        }
    }
}
