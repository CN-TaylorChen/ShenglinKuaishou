//
//  SLAuditionPanel —— 合成完的 AI 语音先听一遍，确认了再去录音替换
//

#import <UIKit/UIKit.h>

@interface SLAuditionPanel : NSObject

+ (BOOL)isEnabled;
+ (void)setEnabled:(BOOL)on;

/// path 必需；duration <= 0 时由播放器自己报。
+ (void)presentWithAudioPath:(NSString *)path
                    duration:(double)duration
                        text:(NSString *)text
                       onUse:(void (^)(void))onUse
                    onCancel:(void (^)(void))onCancel
                     onRetry:(void (^)(void))onRetry;

+ (BOOL)isShowing;
+ (void)stopAndDismiss;

@end
