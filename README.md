# ShenglinKuaishou · 声临·快手版

快手评论区录音转 AI 音色。悬浮球、设置页、玻璃外观整套沿用 **声临·陌陌版**（ShenglinMomo）。

目标 App：快手 14.10.40 赛博版（bundle id `com.jiangjia.gif`）。

## 入口

- **悬浮球**：48pt，四态光晕（空闲灰白 / 录音红 / 合成蓝 / 就绪蓝常亮）。单击展开胶囊、长按进设置、拖动自动贴边并记忆位置。
- 评论顶栏按钮在快手无对应类，自动降级；悬浮球始终可用。

## 执行链路

```
点麦克风 → 录音（球转红）→ 录完落盘
        → 装填音色（语音包 / 本地音频 / 文字合成）→ 就地替换音频文件
        →（或）识别文字 → 豆包 TTS 2.0 合成 → 替换
        → 快手建附件并上传 → 球回灰
```

任一步失败都不动原文件，原声照发。

## 与抖音版的差异

| 抖音版 | 快手版 |
|---|---|
| hook `AWECommentAudioRecorderController.audioFilePath` | hook `createVoiceAttachmentWithFilePath:duration:` 的运行时实现类 |
| 类名固定、编译期 %hook | 类名加固，运行时按 selector 探测并 swizzle |
| 私聊 `AWEIM*` 系列 | 私聊 `imVoiceRecorder:didStopRecordingWithIMVoiceInfo:` |
| bundle `com.ss.iphone.ugc.Aweme` | bundle `com.jiangjia.gif` |

快手类名/方法签名经 IPA（14.10.40）Mach-O 类名表与 selector 表实测确认。

## 编译

```
make            # 产物 ShenglinKuaishou.dylib
```

推送到 GitHub 后由 `.github/workflows/build.yml` 在 macOS runner 上编译并打包 deb（rootless + rootful 各一份）。

注入：TrollTools 选择快手（`com.jiangjia.gif`），注入 dylib 后重启。
