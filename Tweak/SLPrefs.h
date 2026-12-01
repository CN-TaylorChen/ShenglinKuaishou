// 设置持久化（v0.1.14）
// 快手的 NSUserDefaults 在本 App 里重启即清零（口令词已实测），
// 所以所有 AWECA*/SL* 前缀的键都额外镜像一份到沙盒文件，启动时先灌回去。

#import <Foundation/Foundation.h>

// 必须在 %ctor 最早调用：先恢复，再挂钩写入
void SLPrefsInstall(void);

// 手动把当前内存镜像落盘（切后台/退出前兜一次）
void SLPrefsFlush(void);

// 配置文件绝对路径（诊断用）
NSString *SLPrefsFilePath(void);
