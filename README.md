# ShenglinKuaishou · 声临·快手版

快手评论区录音转 AI 音色。悬浮球、设置页、玻璃外观整套沿用 **声临·陌陌版**（ShenglinMomo）。

目标 App：快手 14.10.40 赛博版（bundle id `com.jiangjia.gif`）。

## 入口

- **悬浮球**：48pt，四态光晕（空闲灰白 / 录音红 / 合成蓝 / 就绪蓝常亮）。单击展开胶囊、长按进设置、拖动自动贴边并记忆位置。
- 悬浮球住在**插件自己的浮窗**里（`UIWindowLevelStatusBar + 1`），不挂在快手任何一个窗口上。快手的启动页 / 广告 / 登录引导 / 侧滑容器怎么换来换去，球都不跟着消失；浮窗只在球那一小块吃触摸，其余事件照常落到 App。
- 评论顶栏按钮在快手无对应类，自动降级；悬浮球始终可用。

## 口令兜底

任意输入框里输入（`#` 可用全角）：

| 口令 | 作用 |
|---|---|
| `#ball` / `#球` | 收起 / 叫回悬浮球 |
| `#设置` | 直接打开设置页（球没挂上时唯一的入口） |
| `#复位` | 把球拽回默认位置并强制显示 |
| `#tts 文字#` | 现场合成这段文字 → 装填 → 弹试听卡片（`#`、`;` 或换行收尾） |
| `#听` / `#试听` | 试听槽位里当前装填的那条 |

发完自动回删，不会把口令发出去。

## 执行链路

```
点麦克风 → 录音（球转红）→ 录完落盘
        → 装填音色（语音包 / 本地音频 / 文字合成）→ 转 ADTS 后就地替换音频文件（同容器才播得出来）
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

## 版本记录

- **v0.1.7**：补上陌陌版的「口令 + 试听」——`#tts 文字#` 现场合成、装填并弹试听卡片（用这条 / 重新合成 / 取消），`#听` 试听槽位；`SLKSAudioWriter` / 替换器的诊断日志改走 `SLLog`（此前用 NSLog 落在系统日志，App 日志文件里看不到，导致「replace 失败」查不出原因）。
- **v0.1.6**：修「点开就显示出错了」—— v0.1.5 手搓 ADTS 头写出来的帧不合法。改为用系统 `AudioFile(kAudioFileAAC_ADTSType)` 写 ADTS（头由系统拼），并按原录音文件的采样率/声道重编；写完先用系统解码器回验，验不过就**放弃替换、保留原声**。新增日志 `SLKS-WRITER: target head=` / `verify decode`。
- **v0.1.5**：修「替换 ok 但发出去还是原声」—— 快手录音落盘是 ADTS 裸流 `.aac`，声临合成的是 m4a（MP4 容器），字节直接对拷快手解不出帧。新增 `SLKSAudioWriter`：嗅探目标容器，ADTS 目标先解码成 16k 单声道 PCM、再编 AAC-LC 并手工拼 ADTS 头写回；同时按合成音频真实时长改写语音消息 `duration`；写回后自检文件头并打日志。
- **v0.1.4**：修掉 v0.1.3 的「整屏点不动」—— 透明浮窗在空区域必须由窗口自己 `hitTest` 返回 `nil`，否则 `UIView` 会返回窗口本身、把触摸全吃掉。
- **v0.1.3**：悬浮球改成独立浮窗，修掉「装完没有悬浮球」（v0.1.2 的「窗口还活着就不搬」会把球永久留在已被摘下的旧窗口里）。`%ctor` 全程 try 保护、悬浮球最先装配，任一步失败不再连累球。新增 `#设置` / `#复位` 口令。
- v0.1.2：音频就地替换（inode）、浮窗稳定性、API 配置镜像
- v0.1.1：去掉 5 分钟装填过期
- v0.1.0：单击球直接进设置
