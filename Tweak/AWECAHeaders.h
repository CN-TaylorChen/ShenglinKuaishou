// 快手类声明（14.10.40 赛博版 / bundle com.jiangjia.gif）
// 类名与方法签名经 IPA Mach-O 类名表 + selector 表实测确认。
// 说明：快手 Objective-C 类元数据段被加固，运行时以 NSClassFromString + KVC 兜底为准；
//       这里只声明编译期要直接 %hook 的类，属性一律用 id/KVC 访问避免签名漂移。

#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>

@class KSCommentVoiceInfo;

// 评论语音录制器（KSCommentVoiceRecorder / KSCommentVoiceCommentRecorder 均实现 delegate 回调）
@interface KSCommentVoiceRecorder : NSObject
@end

// 评论语音录制器（另一实现，快捷评论面板）
@interface KSCommentVoiceCommentRecorder : NSObject
@end

// 评论语音面板（voiceCommentPanel:didFinishRecordingWithAttachment: 的实现者）
@interface KSCommentVoicePanel : NSObject
@end

// 评论语音服务：createVoiceAttachmentWithFilePath:duration: 的实现方（附件创建点）
@interface KSCICommentVoiceService : NSObject
+ (id)sharedInstance;
@end

// 评论资源上传器（uploadVoiceResource:progress:completion: 上报点）
@interface KSCommentResourceUploader : NSObject
+ (id)sharedInstance;
@end

// 私聊语音录制器
@interface KSIMVoiceRecorder : NSObject
@property (copy, nonatomic) NSURL *url;
@end

// 评论语音播放器管理
@interface KSCommentVoicePlayerManager : NSObject
@end

// 主题管理（保留以兼容）
@interface KSUIThemeManager : NSObject
+ (BOOL)isLightTheme;
@end

// 长按保存语音用的数据模型（下载管理器签名依赖，保留透传声明）
@interface AWECACommentAudioStub : NSObject
@property (copy, nonatomic) NSString *vID;
@property (copy, nonatomic) NSString *audioFilePath;
@property (nonatomic) long long duration;
@end

@interface AWECommentModel : NSObject
@property (copy, nonatomic) NSString *commentID;
@property (nonatomic) long long duration;
@property (strong, nonatomic) AWECACommentAudioStub *audioModel;
@end
