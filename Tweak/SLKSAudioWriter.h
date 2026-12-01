// SLKSAudioWriter —— 快手语音文件写回器
// CN-TaylorChen | github.com/CN-TaylorChen
//
// 快手（KMP 录音器）落盘的是 ADTS 裸流 .aac，而声临合成出来的是 m4a
// （MP4 容器，AAC 装在盒子里）。把 m4a 字节直接塞进 .aac 路径，快手按 ADTS
// 解析会读不出帧 —— 表现就是「日志 replace ok，但发出去还是原声 / 无声」。
//
// 这里负责把任意音频转成和快手一致的 16kHz 单声道 AAC-LC ADTS 裸流。

#import <Foundation/Foundation.h>

@interface SLKSAudioWriter : NSObject

/// 嗅探文件头：ADTS 同步字 0xFFF（0xFF 0xF0~0xFF）
+ (BOOL)isADTSFileAtPath:(NSString *)path;
+ (BOOL)isADTSData:(NSData *)head;

/// 任意音频文件（m4a/mp3/wav/caf…）→ 16k 单声道 AAC-LC 的 ADTS 裸流。
/// 失败返回 nil；durOut 返回真实时长（秒）。
+ (NSData *)adtsDataFromFile:(NSString *)srcPath duration:(double *)durOut;

/// ADTS 裸流的时长（按帧数估算，每帧 1024 采样 / 16k）
+ (double)durationOfADTSData:(NSData *)data;

/// 就地覆写（截断写同一 inode，快手已打开的句柄能读到新内容）
+ (BOOL)overwritePath:(NSString *)targetPath withData:(NSData *)data;

/// 一步到位：嗅探目标容器 → 需要时转 ADTS → 就地覆写。
/// durOut 返回写下去的音频真实时长（转码失败回退原始字节时为 0）。
+ (BOOL)writeAudioFile:(NSString *)srcPath
                toPath:(NSString *)targetPath
              duration:(double *)durOut
                 bytes:(NSUInteger *)lenOut;

@end
