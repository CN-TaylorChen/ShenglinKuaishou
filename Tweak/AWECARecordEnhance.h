// 录音转音色
// CN-TaylorChen | github.com/CN-TaylorChen

#import <Foundation/Foundation.h>

#define kAWECAEnhanceEnabled @"AWECAEnhanceEnabled"
#define kAWECAStatusDotTag   19527
// 识别资源 ID（留空 = 默认 2.0 标准版 volc.seedasr.auc；1.0 历史版填 volc.bigasr.auc）
#define kAWECAASRResourceId  @"AWECAASRResourceId"

@interface AWECARecordEnhance : NSObject

+ (instancetype)shared;

@property (nonatomic, assign) BOOL enhanceEnabled;
@property (nonatomic, assign, readonly) BOOL armed;
@property (nonatomic, assign, readonly) BOOL cancelledTake;
/// 取消标记是否还在有效窗口内（>1s 视为陈旧，放行本条录音）
- (BOOL)isCancelFresh;

+ (BOOL)shouldShowStatusDot;
+ (void)refreshStatusDots;

- (void)armFromCommentButton;
- (void)markCommentTakeStarted;
- (void)markCommentTakeCancelled;

- (BOOL)shouldRunForCommentRecording;
// 替换槽里是否已经装了一发本地音频（语音包 / 本地文件 / 文字合成）。
// 装了就走「直接换文件」，绝不再跑 ASR+TTS —— 否则用户选的语音包会被合成结果覆盖，
// 而且白花一次识别和合成的额度。
- (BOOL)hasArmedLocalAudio;
// 这一发用掉了：清空槽位，不弹提示
- (void)consumeArmedLocalAudio;
- (BOOL)shouldSkipStickyReplaceForPath:(NSString *)path;

- (void)beginIfNeededAtPath:(NSString *)path;
- (void)waitForEnhancedPath:(NSString *)path
                 completion:(void(^)(BOOL ok, NSString *message))completion;

@end
