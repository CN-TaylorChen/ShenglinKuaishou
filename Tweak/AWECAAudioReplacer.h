// 语音替换
// CN-TaylorChen | github.com/CN-TaylorChen

#import <Foundation/Foundation.h>

@interface AWECAAudioReplacer : NSObject

+ (instancetype)shared;

@property (nonatomic, assign) BOOL enabled;
@property (nonatomic, copy) NSString *replacementAudioPath;
@property (nonatomic, copy) NSString *ttsAudioPath;
@property (nonatomic, readonly) BOOL isUsingTTS;

/// v0.1.5：最近一次写回的真实时长（秒，0 = 未知）。快手语音消息的秒数取自录音，
/// 文件换成 1 秒的合成音后秒数还是 5，播放/上传都对不上，上层据此改 duration。
@property (nonatomic, assign) double lastWrittenDuration;
/// 最近一次写回是否成功（状态栏/日志用）
@property (nonatomic, assign) BOOL lastWriteOK;

- (void)setReplacementFromPath:(NSString *)path completion:(void(^)(BOOL success))completion;

- (void)setReplacementFromTTSPath:(NSString *)path
                             text:(NSString *)text
                        voiceName:(NSString *)voiceName
                       completion:(void(^)(BOOL success))completion;

- (void)clearReplacement;

// 用掉这一发：清空槽位但**不弹提示**、不打扰用户。
// clearReplacement 会 toast「已关闭语音替换」，那是给用户手动关开关用的，
// 装填后成功替换完再弹这句等于每发都报一次错。
- (void)consumeReplacement;
- (BOOL)replaceAudioAtPath:(NSString *)targetPath;
- (void)saveState;
- (void)loadState;

@end
