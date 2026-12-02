// 全局设置备份 / 还原（v0.1.26 起从「只备 API」扩到全部设置）
//
// 备份范围：本插件写进 NSUserDefaults 的所有键 —— 火山 / Fish / TOS 凭证、
// 引擎、音色、模型、情绪勾选、语速/音量/音调、合成口令、语音装填状态、
// 悬浮球图标与位置、主页伪装、各类开关。
// 不含：音色库 / 语音包这些大块数据与缓存文件（避免备份文件几十 MB）。
//
// 导出为 JSON（Documents/ShenglinKuaishou/backup/sl-backup-YYYYMMDD-HHmmss.json），
// 再由系统分享面板存到「文件」/隔空投送；还原走 UIDocumentPicker 选回同一个文件。
//
// 安全约束：只认白名单前缀里的键（AWEC / SL / SLProf.），
// 文件里多出来的键一律忽略，不会被写进 NSUserDefaults。

#import <Foundation/Foundation.h>

@interface SLAPIBackup : NSObject

/// 采集当前设置（不会抛异常；没设过的项为空串/默认值）
+ (NSDictionary *)snapshot;

/// 一句话描述备份内容，用于导出/还原前的确认提示
+ (NSString *)summaryOfSnapshot:(NSDictionary *)snap;

/// 导出到 Documents/ShenglinKuaishou/backup/，返回文件路径；失败返回 nil 并回传原因
+ (NSString *)exportToFileError:(NSString **)err;

/// 读取并校验备份文件（schema 不对 / 不是 JSON 都会回传原因）
+ (NSDictionary *)readFileAtURL:(NSURL *)url error:(NSString **)err;

/// 按白名单还原；成功返回 YES
+ (BOOL)applySnapshot:(NSDictionary *)snap error:(NSString **)err;

@end
