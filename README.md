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
| `<口令词> 文字` | 默认口令词 `#tts`（可在设置页「语音口令」改）。在输入框打「#tts 你好」然后**点发送**：拦下发送 → 合成 → 弹试听；合成失败文字回填输入框、这条不发 |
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

- **v0.1.13**：口令词改用「文件优先 + defaults 兜底」双写（`Documents/ShenglinKuaishou/command_word.txt`），解决重启回到 `#tts`；判定同时接受自定义词和 `#tts`；恢复 v0.1.7「尾部 `#` 立即合成」的兜底路径；文本变化无条件打 `CHG cls=… text=… word=…` 诊断。录音转语音补 `TOS 上传开始/结果`、`ASR submit status`、`ASR 中止：未配置 TOS` 三条日志。
- **v0.1.12**：修 v0.1.11 的启动闪退 —— `@[NSStringFromClass(object_getClass([UIApplication sharedApplication]))]` 在 constructor 阶段 `sharedApplication` 还是 nil，`NSStringFromClass(Nil)` 返回 nil，往字面量数组里插 nil 直接抛异常。改成 nil 安全收集，并把装配拆成 `SLInstallSendHooks()`：启动挂一次、1.5 秒后补挂一次（那时真实 UIApplication 子类才存在）。
- **v0.1.11**：口令彻底重做判定链 —— 输入框改强引用 + 缓存失效时全窗口扫「含口令的输入框」；钩子按快手自己的 `UIApplication` 子类挂（原来只挂 `UIApplication`，子类重写就绕过去了），`sendAction`/`UIControl`/`sendEvent` 三层都挂并逐个打结果；输入框出现 `#` 就打原文诊断。设置页标题改「声临 · 快手版」，版本号改由 Makefile 用 control 的 `PACKAGE_VERSION` 注入，不再手写常量。
- **v0.1.10**：语音气泡秒数显示 0 —— 快手这个字段是**毫秒**，原来写了 1.3 被当成 1ms；改成按原值量级自动判单位，并 dump 一次 `VOICE-INFO` 便于核对字段名。发送拦截补 `UIControl sendAction:to:forEvent:` 一层 + 「输入框同一行右侧」判定 + `ctlSend`/`tap hit=` 诊断；设置页口令改成陌陌式「合成口令」一行、点进去弹窗修改。
- **v0.1.9**：修双声道 PCM 喂给编码器时步长写死成单声道，导致音频被腰斩（「替换成功但只有 0 秒」）；回验增加「时长必须接近原长」的判定。口令发送拦截加第二层：除 `UIApplication sendAction:` 外再挂 `sendEvent:`，按点击落点判断发送键（快手自绘按钮不走 sendAction），并打出 `tap hit=` 诊断。
- **v0.1.8**：修 ADTS 头位序解析错误（v0.1.7 把 `0x5E` 读成 7350Hz，AAC 编码器直接 `convnew` 失败 → 「发送完还是原声」）；编码改为按「原参数 → 44.1k/22.05k/16k + 单声道」逐个降级重试，任一能回验通过就写回。口令改成陌陌版语义：**尾部不用加 `#`，点发送才合成**，失败把文字放回输入栏、不发送；口令词可在设置页自定义。
- **v0.1.7**：补上陌陌版的「口令 + 试听」——`#tts 文字#` 现场合成、装填并弹试听卡片（用这条 / 重新合成 / 取消），`#听` 试听槽位；`SLKSAudioWriter` / 替换器的诊断日志改走 `SLLog`（此前用 NSLog 落在系统日志，App 日志文件里看不到，导致「replace 失败」查不出原因）。
- **v0.1.6**：修「点开就显示出错了」—— v0.1.5 手搓 ADTS 头写出来的帧不合法。改为用系统 `AudioFile(kAudioFileAAC_ADTSType)` 写 ADTS（头由系统拼），并按原录音文件的采样率/声道重编；写完先用系统解码器回验，验不过就**放弃替换、保留原声**。新增日志 `SLKS-WRITER: target head=` / `verify decode`。
- **v0.1.5**：修「替换 ok 但发出去还是原声」—— 快手录音落盘是 ADTS 裸流 `.aac`，声临合成的是 m4a（MP4 容器），字节直接对拷快手解不出帧。新增 `SLKSAudioWriter`：嗅探目标容器，ADTS 目标先解码成 16k 单声道 PCM、再编 AAC-LC 并手工拼 ADTS 头写回；同时按合成音频真实时长改写语音消息 `duration`；写回后自检文件头并打日志。
- **v0.1.4**：修掉 v0.1.3 的「整屏点不动」—— 透明浮窗在空区域必须由窗口自己 `hitTest` 返回 `nil`，否则 `UIView` 会返回窗口本身、把触摸全吃掉。
- **v0.1.3**：悬浮球改成独立浮窗，修掉「装完没有悬浮球」（v0.1.2 的「窗口还活着就不搬」会把球永久留在已被摘下的旧窗口里）。`%ctor` 全程 try 保护、悬浮球最先装配，任一步失败不再连累球。新增 `#设置` / `#复位` 口令。
- v0.1.2：音频就地替换（inode）、浮窗稳定性、API 配置镜像
- v0.1.1：去掉 5 分钟装填过期
- v0.1.0：单击球直接进设置

<!-- build retrigger 20261201T074922 -->
