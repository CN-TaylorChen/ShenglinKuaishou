// 备份 / 还原的入口动作（v0.1.27）
// 从「API 凭证」二级页搬到主设置页后，导出/挑选就要能被任何页面直接调起，
// 所以把分享面板 + 文档选择器 + 还原确认整条链路收在这个小类里。

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

@interface SLBackupActions : NSObject

/// 导出全部设置，弹系统分享面板存到「文件」/隔空投送
+ (void)exportFrom:(UIViewController *)host;

/// 选一个 .json 还原；completion 回传是否成功（用于刷新宿主表格）
+ (void)restoreFrom:(UIViewController *)host completion:(void (^)(BOOL ok))completion;

@end
