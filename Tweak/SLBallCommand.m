// v0.5.7：#ball 口令 —— 在任意输入框里打 #ball，立刻把悬浮球收起来 / 叫出来。
// v0.1.3：补齐成一套口令，球本身出问题时也能自救：
//   #ball / #球  收球、叫球
//   #设置        直接进设置页（球没挂上时唯一的入口）
//   #复位        球被拖丢 / 位置记坏了，拽回默认位置并强制显示
//
// 为什么用「输入框监听」而不是钩某个发送按钮：
//   抖音的输入框有聊天、评论、搜索、资料好几套，各自不同的类，钩发送键要一个个找；
//   而「文本变化」这件事全 App 只有一个来源 —— UITextField / UITextView 的两条通知。
//   监听它，等于一次覆盖所有输入框，也不用碰任何发送逻辑（永不误发消息）。
//
// 命中之后不是直接 setText:，而是逐字 deleteBackward：
//   走的是正常输入通道，抖音自己的草稿、发送键可用状态、@ 高亮都会跟着更新；
//   直接赋空串会让它内部的 attributedText / draft 状态和外层显示不一致。
#import "SLBallCommand.h"
#import "SLEntry.h"
#import "SLLog.h"
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

// v0.1.3：完整口令表。中文别名更好打，也不再需要用户记住英文拼写。
static NSArray<NSString *> *SLBallTokens(void) {
    static NSArray *tokens = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        tokens = @[@"#ball", @"#球", @"#设置", @"#复位"];
    });
    return tokens;
}

static BOOL sSLBallBusy = NO;

// 输入框里的原文（UITextField / UITextView 都走 text；自绘输入框退回 KVC 兜底）
static NSString *SLBallRawText(id obj) {
    if ([obj isKindOfClass:[UITextField class]]) return [(UITextField *)obj text];
    if ([obj isKindOfClass:[UITextView class]]) return [(UITextView *)obj text];
    @try {
        id v = [obj valueForKey:@"text"];
        return [v isKindOfClass:[NSString class]] ? v : nil;
    } @catch (NSException *e) {
        return nil;
    }
}

// 逐字回删，走正常输入通道
static BOOL SLBallErase(id obj, NSUInteger count) {
    if (!count || count > 64) return NO;
    if (![obj conformsToProtocol:@protocol(UIKeyInput)]) return NO;
    id<UIKeyInput> ki = (id<UIKeyInput>)obj;
    for (NSUInteger i = 0; i < count; i++) [ki deleteBackward];
    return YES;
}

// 找出「出现在末尾」的那条口令：# 后面必须干净（允许空格），
// 这样 "#balloon" / "#球迷" 都不会误触发，输入框里已有草稿时也能用。
static NSString *SLBallMatchToken(NSString *scan, NSRange *outRange) {
    NSString *bestToken = nil;
    NSRange best = NSMakeRange(NSNotFound, 0);
    for (NSString *t in SLBallTokens()) {
        NSRange r = [scan rangeOfString:t
                                 options:(NSBackwardsSearch | NSCaseInsensitiveSearch)];
        if (r.location == NSNotFound) continue;
        if (!bestToken || r.location > best.location) {
            bestToken = t;
            best = r;
        }
    }
    if (!bestToken) return nil;
    NSString *tail = [scan substringFromIndex:NSMaxRange(best)];
    if ([tail stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].length) return nil;
    if (outRange) *outRange = best;
    return bestToken;
}


// v0.1.8：口令跟陌陌版一致 —— 后缀不用加 #，点「发送」那一刻才合成。
//   输入框里打「<口令词> 文字」，按发送 → 拦下来 → 合成 → 弹试听；
//   合成失败就把文字原样放回输入框，这条不发出去。
// 口令词可自定义（设置页「语音口令」，默认 #tts）。
// v0.1.13：NSUserDefaults 在这个 App 里存不住口令词（重启就回到 #tts），
// 改成「文件优先 + defaults 兜底」双写：文件在 Documents/ShenglinKuaishou/command_word.txt，
// 只要文档目录还在，口令词就不会丢。
static NSString *SLCommandWordDir(void) {
    NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/ShenglinKuaishou"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

static NSString *SLCommandWordFilePath(void) {
    return [SLCommandWordDir() stringByAppendingPathComponent:@"command_word.txt"];
}

void SLSetTTSCommandWord(NSString *word) {
    NSString *w = [word stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    if (w.length) {
        [d setObject:w forKey:@"SLTTSCommandWord"];
        [w writeToFile:SLCommandWordFilePath() atomically:YES encoding:NSUTF8StringEncoding error:nil];
    } else {
        [d removeObjectForKey:@"SLTTSCommandWord"];
        [[NSFileManager defaultManager] removeItemAtPath:SLCommandWordFilePath() error:nil];
    }
    [d synchronize];
    SLLog(@"SL-MOMO: 口令词已保存 -> %@ (file=%@)", w.length ? w : @"(默认 #tts)",
          w.length ? @"ok" : @"cleared");
}

NSString *SLTTSCommandWord(void) {
    NSString *w = [NSString stringWithContentsOfFile:SLCommandWordFilePath()
                                            encoding:NSUTF8StringEncoding error:nil];
    w = [w stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!w.length) w = [[NSUserDefaults standardUserDefaults] objectForKey:@"SLTTSCommandWord"];
    if (!w.length) w = @"#tts";
    return w;
}

// 命中口令则返回要合成的文字，否则 nil
static NSString *SLCommandText(NSString *raw) {
    if (!raw.length) return nil;
    NSString *scan = [raw stringByReplacingOccurrencesOfString:@"＃" withString:@"#"];
    NSString *trim = [scan stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *word = SLTTSCommandWord();
    NSArray *words = ([word isEqualToString:@"#tts"] ? @[word] : @[word, @"#tts"]);
    for (NSString *w in words) {
        if (trim.length < w.length + 1) continue;
        if (![[trim lowercaseString] hasPrefix:[w lowercaseString]]) continue;
        NSString *tail = [trim substringFromIndex:w.length];
        tail = [tail stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        while (tail.length && ([tail hasPrefix:@":"] || [tail hasPrefix:@"："])) {
            tail = [[tail substringFromIndex:1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        }
        if (tail.length) return tail;
    }
    return nil;
}

// 按钮是不是「发送」：把自身和子视图里的文字都捞出来判一下，
// 快手评论区那个发送键是自绘 view，光看 UIButton 标题拿不到。
static NSString *SLViewTexts(UIView *v) {
    NSMutableString *s = [NSMutableString string];
    if ([v isKindOfClass:[UILabel class]]) [s appendFormat:@" %@", ((UILabel *)v).text ?: @""];
    if ([v isKindOfClass:[UIButton class]]) {
        UIButton *b = (UIButton *)v;
        [s appendFormat:@" %@", ([b titleForState:UIControlStateNormal] ?: @"")];
        [s appendFormat:@" %@", (b.currentTitle ?: @"")];
    }
    [s appendFormat:@" %@ %@", (v.accessibilityLabel ?: @""), (v.accessibilityIdentifier ?: @"")];
    for (UIView *sub in v.subviews) [s appendString:SLViewTexts(sub)];
    return s;
}

static UIView *sSLLastInputView = nil;   // v0.1.11：强引用，弱引用被清空后所有钩子都会静默

// v0.1.15：口令的「待发送」快照。
// 实测 tap 时 SLResolveInput 常常返回 nil（快手输入框此刻可能被移出窗口树），
// 于是发送拦截一次都进不去（日志里全是 tap-noinput）。把最近一次命中的
// 输入框/原文/正文缓存下来，点发送时哪怕解析不到输入框也能拦。
static UIView *sSLPendingView = nil;
static NSString *sSLPendingRaw = nil;
static NSString *sSLPendingText = nil;

static void SLPendingUpdate(id view, NSString *raw) {
    NSString *cmd = raw.length ? SLCommandText(raw) : nil;
    if (cmd.length && [view isKindOfClass:[UIView class]]) {
        sSLPendingView = (UIView *)view;
        sSLPendingRaw = raw;
        sSLPendingText = cmd;
    } else if (!raw.length) {
        sSLPendingView = nil;
        sSLPendingRaw = nil;
        sSLPendingText = nil;
    }
}

static void SLPendingClear(void) {
    sSLPendingView = nil;
    sSLPendingRaw = nil;
    sSLPendingText = nil;
}

static NSArray<UIWindow *> *SLAllWindows(void) {
    NSMutableArray *arr = [NSMutableArray array];
    if (@available(iOS 13.0, *)) {
        for (UIScene *sc in [UIApplication sharedApplication].connectedScenes) {
            if (![sc isKindOfClass:[UIWindowScene class]]) continue;
            [arr addObjectsFromArray:((UIWindowScene *)sc).windows];
        }
    }
    if (!arr.count) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        for (UIWindow *w in [UIApplication sharedApplication].windows) [arr addObject:w];
#pragma clang diagnostic pop
    }
    return arr;
}

static UIView *SLScanInputs(UIView *root, BOOL commandOnly) {
    if (!root || root.hidden || root.alpha < 0.01) return nil;
    if ([root isKindOfClass:[UITextView class]] || [root isKindOfClass:[UITextField class]]) {
        NSString *t = SLBallRawText(root);
        if (t.length) {
            if (!commandOnly) return root;
            if (SLCommandText(t).length) return root;
        }
    }
    for (UIView *sub in root.subviews) {
        UIView *r = SLScanInputs(sub, commandOnly);
        if (r) return r;
    }
    return nil;
}

// 优先用最近一次变化的输入框；它不在了就按「谁身上有口令」在全窗口找一遍
static UIView *SLResolveInput(void) {
    if (sSLLastInputView) {
        NSString *t = SLBallRawText(sSLLastInputView);
        if (t.length) return sSLLastInputView;
    }
    for (UIWindow *w in SLAllWindows()) {
        UIView *r = SLScanInputs(w, YES);
        if (r) return r;
    }
    for (UIWindow *w in SLAllWindows()) {
        UIView *r = SLScanInputs(w, NO);
        if (r && [r isFirstResponder]) return r;
    }
    return nil;
}

static BOOL SLLooksLikeSend(id sender) {
    if (![sender isKindOfClass:[UIView class]]) return NO;
    // 命中点可能是发送键里的图标 / 文字 label，往上三层一起看
    UIView *v = (UIView *)sender;
    for (int depth = 0; v && depth < 3; depth++, v = v.superview) {
        NSString *t = [[SLViewTexts(v) lowercaseString] copy];
        if (t.length && ([t containsString:@"发送"] || [t containsString:@"发布"] ||
                         [t containsString:@"send"] || [t containsString:@"post"])) {
            return YES;
        }
    }
    return NO;
}

// 发送键常常是输入条里一个没有文字的图标：命中点落在输入框同一行、且在它右侧，
// 又不在输入框内部，就当成发送（只在命中口令时才会走到这里，误触面很小）
static BOOL SLHitInInputBar(UIView *hit, UIView *input) {
    if (!hit || !input || hit == input) return NO;
    if ([hit isDescendantOfView:input]) return NO;
    UIView *anc = input.superview;
    for (int i = 0; i < 6 && anc; i++, anc = anc.superview) {
        if (![hit isDescendantOfView:anc]) continue;
        CGRect hr = [hit convertRect:hit.bounds toView:nil];
        CGRect ir = [input convertRect:input.bounds toView:nil];
        if (CGRectGetMidX(hr) >= CGRectGetMinX(ir) - 8) return YES;
    }
    return NO;
}

// 快手私聊的文字发送是键盘右下角那颗 return 键，属于键盘窗口而不是输入条：
// 命中点落在键盘窗口内、且视图里带「发送/send」文字，就认。
// 兜底再宽一点：键盘窗口内、屏幕右侧 30% 且下方 45% 的 UIControl —— 只有口令待发送时才会走到这里。
static BOOL SLLooksLikeKeyboardSend(UIView *hit) {
    if (!hit) return NO;
    UIWindow *w = hit.window;
    NSString *wc = w ? NSStringFromClass([w class]) : @"";
    if (![wc containsString:@"TextEffect"] && ![wc containsString:@"Keyboard"]) return NO;
    NSString *t = [[SLViewTexts(hit) lowercaseString] copy];
    if (t.length && ([t containsString:@"发送"] || [t containsString:@"send"])) return YES;
    if ([hit isKindOfClass:[UIControl class]]) {
        CGRect hr = [hit convertRect:hit.bounds toView:nil];
        CGRect wr = w.bounds;
        if (CGRectGetMidX(hr) > CGRectGetWidth(wr) * 0.70 &&
            CGRectGetMidY(hr) > CGRectGetHeight(wr) * 0.55) return YES;
    }
    return NO;
}

static BOOL SLLooksLikeSendClass(id sender) {
    if (![sender isKindOfClass:[UIView class]]) return NO;
    UIView *v = (UIView *)sender;
    for (int depth = 0; v && depth < 3; depth++, v = v.superview) {
        NSString *cn = NSStringFromClass([v class]);
        if ([cn rangeOfString:@"Send" options:NSCaseInsensitiveSearch].location != NSNotFound ||
            [cn rangeOfString:@"Submit" options:NSCaseInsensitiveSearch].location != NSNotFound) return YES;
    }
    return NO;
}


static IMP sSLOrigAppSend = NULL;
static BOOL sSLSendingCommand = NO;

static void SLWriteBackText(id input, NSString *text) {
    dispatch_async(dispatch_get_main_queue(), ^{
        @try {
            if ([input isKindOfClass:[UITextField class]]) ((UITextField *)input).text = text;
            else if ([input isKindOfClass:[UITextView class]]) ((UITextView *)input).text = text;
            else if ([input respondsToSelector:@selector(setText:)]) [input setText:text];
            else [input setValue:text forKey:@"text"];
        } @catch (NSException *e) {
            SLLog(@"SL-MOMO: 回填文字失败 %@", e.reason);
        }
    });
}

// 触发一次口令：清空输入 → 合成 → 弹试听；失败把原文回填，这条不发
static BOOL SLTakeOverCommand(id input, NSString *raw) {
    NSString *cmdText = SLCommandText(raw);
    if (!cmdText.length || !input) return NO;
    if (sSLSendingCommand) return NO;
    sSLSendingCommand = YES;
    @try {
        if (!SLBallErase(input, raw.length)) SLWriteBackText(input, @"");
    } @finally {
        sSLSendingCommand = NO;
    }
    SLPendingClear();
    SLLog(@"SL-MOMO: 发送拦截 -> 合成口令 len=%lu text=%@", (unsigned long)cmdText.length, cmdText);
    SLQuickTTSFromTextWithRestore(cmdText, ^{
        SLLog(@"SL-MOMO: 合成失败，文字回填输入框，不发送");
        SLWriteBackText(input, raw);
    });
    return YES;
}

static IMP sSLOrigAppSendEvent = NULL;

// 快手的发送键常常是自绘 view + 手势，根本不走 sendAction，
// 所以在 UIApplication sendEvent: 这一层按「点击落点」再兜一次。
static void hook_appSendEvent(id self, SEL _cmd, UIEvent *event) {
    @try {
        UIView *input = SLResolveInput();
        // v0.1.15：解析不到输入框时退回「最近一次命中口令的那个输入框」
        if (!input) input = sSLPendingView;
        if (event && event.type == UIEventTypeTouches && !sSLSendingCommand &&
            (input || sSLPendingRaw.length)) {
            NSString *raw = input ? SLBallRawText(input) : nil;
            if (!raw.length) raw = sSLPendingRaw;
            if (raw.length && SLCommandText(raw).length) {
                for (UITouch *t in event.allTouches) {
                    if (t.phase != UITouchPhaseEnded && t.phase != UITouchPhaseCancelled) continue;
                    UIWindow *w = t.window;
                    if (!w) continue;
                    CGPoint p = [t locationInView:w];
                    UIView *hit = [w hitTest:p withEvent:event];
                    if (!hit) continue;
                    BOOL sendish = SLLooksLikeSend(hit) || SLLooksLikeSendClass(hit) ||
                                   SLLooksLikeKeyboardSend(hit) ||
                                   (input && SLHitInInputBar(hit, input));
                    SLLog(@"SL-MOMO: tap hit=%@ win=%@ sendish=%d texts=%@ pt=%.0f,%.0f",
                          NSStringFromClass([hit class]),
                          hit.window ? NSStringFromClass([hit.window class]) : @"(nil)",
                          sendish ? 1 : 0,
                          [(SLViewTexts(hit) ?: @"") stringByReplacingOccurrencesOfString:@"\n" withString:@" "],
                          p.x, p.y);
                    if (sendish && input && SLTakeOverCommand(input, raw)) {
                        SLPendingClear();
                        return;   // 不调原实现 → 这次点击被吞掉
                    }
                }
            }
        }
    } @catch (NSException *e) {
        SLLog(@"SL-MOMO: sendEvent 异常 %@", e.reason);
    }
    if (sSLOrigAppSendEvent) ((void (*)(id, SEL, UIEvent *))sSLOrigAppSendEvent)(self, _cmd, event);
}

static IMP sSLOrigCtlSend = NULL;

// UIControl 自己的 sendAction:to:forEvent: —— UIButton 系的按钮走这条，不经过 UIApplication
static BOOL hook_ctlSendAction(id self, SEL _cmd, SEL action, id target, UIEvent *event) {
    @try {
        UIView *input = SLResolveInput();
        if (input && !sSLSendingCommand) {
            NSString *raw = SLBallRawText(input);
            if (SLCommandText(raw).length) {
                UIView *v = [self isKindOfClass:[UIView class]] ? (UIView *)self : nil;
                BOOL sendish = SLLooksLikeSend(v) || SLLooksLikeSendClass(v) || SLHitInInputBar(v, input);
                SLLog(@"SL-MOMO: ctlSend cls=%@ sel=%@ sendish=%d", NSStringFromClass([self class]),
                      NSStringFromSelector(action), sendish ? 1 : 0);
                if (sendish && SLTakeOverCommand(input, raw)) return NO;
            }
        }
    } @catch (NSException *e) {
        SLLog(@"SL-MOMO: ctlSend 异常 %@", e.reason);
    }
    if (sSLOrigCtlSend) return ((BOOL (*)(id, SEL, SEL, id, UIEvent *))sSLOrigCtlSend)(self, _cmd, action, target, event);
    return NO;
}

static BOOL hook_appSendAction(id self, SEL _cmd, SEL action, id target, id sender, id event) {
    @try {
        UIView *input = SLResolveInput();
        if (input) {
            NSString *raw = SLBallRawText(input);
            if (SLCommandText(raw).length) {
                SLLog(@"SL-MOMO: sendAction sender=%@ texts=%@", NSStringFromClass([sender class]),
                      [(SLViewTexts((UIView *)sender) ?: @"") stringByReplacingOccurrencesOfString:@"\n" withString:@" "]);
                if (SLLooksLikeSend(sender) || SLLooksLikeSendClass(sender)) {
                    if (SLTakeOverCommand(input, raw)) return NO;   // 吞掉这次发送
                }
            }
        }
    } @catch (NSException *e) {
        SLLog(@"SL-MOMO: 发送拦截异常 %@", e.reason);
    }
    if (sSLOrigAppSend) {
        return ((BOOL (*)(id, SEL, SEL, id, id, id))sSLOrigAppSend)(self, _cmd, action, target, sender, event);
    }
    return NO;
}

// #听 / #试听：立刻试听槽位里那条（这条不涉及发送，就地触发最顺手）
static BOOL SLBallHandleListenToken(id obj, NSString *raw, NSString *scan) {
    NSString *trim = [scan stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    for (NSString *t in @[@"#听", @"#试听"]) {
        if (![trim hasSuffix:t]) continue;
        NSRange r = [trim rangeOfString:t options:NSBackwardsSearch];
        NSUInteger del = raw.length - r.location;
        sSLBallBusy = YES;
        @try {
            if (!SLBallErase(obj, del)) {
                if ([obj isKindOfClass:[UITextField class]]) ((UITextField *)obj).text = @"";
                else if ([obj isKindOfClass:[UITextView class]]) ((UITextView *)obj).text = @"";
            }
            SLLog(@"SL-MOMO: %@ command", t);
            SLQuickAuditionArmed();
        } @finally {
            sSLBallBusy = NO;
        }
        return YES;
    }
    return NO;
}

static void SLBallHandleChange(NSNotification *note) {
    if (sSLBallBusy) return;   // 回删本身会再触发通知，别递归
    id obj = note.object;
    if (!obj) return;

    NSString *raw = SLBallRawText(obj);
    if (!raw.length) return;

    if ([obj isKindOfClass:[UIView class]]) sSLLastInputView = (UIView *)obj;
    // v0.1.13 无条件诊断：每次文本变化都记一条（同名文本只记一次），
    // 这样「通知到底有没有来」和「读到的原文是什么」两个问题一次就能看死。
    static NSString *sSLDbgLastText = nil;
    if (raw.length <= 60 && ![raw isEqualToString:sSLDbgLastText]) {
        sSLDbgLastText = raw;
        SLLog(@"CHG cls=%@ len=%lu text=%@ word=%@", NSStringFromClass([obj class]),
              (unsigned long)raw.length, raw, SLTTSCommandWord());
    }
    SLPendingUpdate(obj, raw);

    NSString *scan = [raw stringByReplacingOccurrencesOfString:@"＃" withString:@"#"];

    // 兼容 v0.1.7 的老姿势：文本以 # 结尾立刻合成（这条路径用户验证过是通的，
    // 发送拦截要是失灵，至少还有它兜底）
    if ([scan hasSuffix:@"#"]) {
        NSString *body = [scan substringToIndex:scan.length - 1];
        NSString *cmdEarly = SLCommandText(body);
        if (cmdEarly.length) {
            sSLBallBusy = YES;
            @try {
                if (!SLBallErase(obj, raw.length)) {
                    if ([obj isKindOfClass:[UITextField class]]) ((UITextField *)obj).text = @"";
                    else if ([obj isKindOfClass:[UITextView class]]) ((UITextView *)obj).text = @"";
                }
            } @finally {
                sSLBallBusy = NO;
            }
            SLLog(@"SL-MOMO: 尾部#触发合成 text=%@", cmdEarly);
            SLPendingClear();
            SLQuickTTSFromText(cmdEarly);
            return;
        }
    }
    if (SLBallHandleListenToken(obj, raw, scan)) return;
    NSRange r = NSMakeRange(NSNotFound, 0);
    NSString *token = SLBallMatchToken(scan, &r);
    if (!token) return;

    // 从 token 起到末尾一起删掉：连同后面可能多打的空格
    NSUInteger n = raw.length - r.location;

    sSLBallBusy = YES;
    @try {
        if (!SLBallErase(obj, n)) {
            // 实在删不动就退回直接清空，至少别让口令留在框里被发出去
            if ([obj isKindOfClass:[UITextField class]]) ((UITextField *)obj).text = @"";
            else if ([obj isKindOfClass:[UITextView class]]) ((UITextView *)obj).text = @"";
        }
        if ([token isEqualToString:@"#设置"]) {
            SLLog(@"SL-MOMO: #设置 command -> open settings");
            SLOpenSettingsFromCommand();
        } else if ([token isEqualToString:@"#复位"]) {
            SLLog(@"SL-MOMO: #复位 command -> reset position");
            SLResetFloatPosition();
        } else {
            BOOL hidden = !SLFloatIsHidden();
            SLSetFloatHidden(hidden);
            SLLog(@"SL-MOMO: %@ command -> %@", token, hidden ? @"hidden" : @"shown");
        }
    } @finally {
        sSLBallBusy = NO;
    }
}

// 把三层钩子挂到「真实运行时的 UIApplication 类」和 UIApplication 本身
static void SLInstallSendHooks(void) {
    SEL actSel = @selector(sendAction:to:from:forEvent:);
    SEL ctlSel = @selector(sendAction:to:forEvent:);
    SEL evSel = @selector(sendEvent:);
    // 注意：constructor 跑的时候 sharedApplication 可能还是 nil，
    // 直接 @[NSStringFromClass(...)] 会因为插进 nil 抛异常 —— 整包在启动时就崩。
    NSMutableArray *names = [NSMutableArray array];
    @try {
        UIApplication *app = [UIApplication sharedApplication];
        if (app) {
            NSString *cn = NSStringFromClass(object_getClass(app));
            if (cn.length) [names addObject:cn];
        }
    } @catch (NSException *e) {}
    if (!names.count) {
        NSString *cn = NSStringFromClass([UIApplication class]);
        if (cn.length) [names addObject:cn];
    }
    if (![names containsObject:NSStringFromClass([UIApplication class])]) {
        [names addObject:NSStringFromClass([UIApplication class])];
    }
    for (NSString *cn in names) {
        Class cls = NSClassFromString(cn);
        if (!cls) continue;
        BOOL a = NO, c = NO, e = NO;
        Method m1 = class_getInstanceMethod(cls, actSel);
        if (m1 && !sSLOrigAppSend) {
            sSLOrigAppSend = method_getImplementation(m1);
            method_setImplementation(m1, (IMP)hook_appSendAction);
            a = YES;
        }
        Method m2 = class_getInstanceMethod([UIControl class], ctlSel);
        if (m2 && !sSLOrigCtlSend) {
            sSLOrigCtlSend = method_getImplementation(m2);
            method_setImplementation(m2, (IMP)hook_ctlSendAction);
            c = YES;
        }
        Method m3 = class_getInstanceMethod(cls, evSel);
        if (m3 && !sSLOrigAppSendEvent) {
            sSLOrigAppSendEvent = method_getImplementation(m3);
            method_setImplementation(m3, (IMP)hook_appSendEvent);
            e = YES;
        }
        SLLog(@"SL-MOMO: 钩子 %@ sendAction=%d UIControl=%d sendEvent=%d", cn, a ? 1 : 0, c ? 1 : 0, e ? 1 : 0);
    }
}

void SLBallCommandStart(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        for (NSString *name in @[UITextFieldTextDidChangeNotification,
                                 UITextViewTextDidChangeNotification]) {
            [nc addObserverForName:name
                            object:nil
                             queue:[NSOperationQueue mainQueue]
                        usingBlock:^(NSNotification *n) {
                            @try { SLBallHandleChange(n); } @catch (NSException *e) {
                                SLLog(@"#ball 处理异常: %@", e.reason);
                            }
                        }];
        }
        // v0.1.11：快手把 UIApplication 换成了自己的子类（也可能重写 sendEvent:/sendAction:），
        // 只挂 [UIApplication class] 会被绕过去。真实子类在启动时才存在，所以先挂一次，1.5s 后再补挂一次。
        SLInstallSendHooks();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            @try { SLInstallSendHooks(); } @catch (NSException *e) {
                SLLog(@"SL-MOMO: 补挂异常 %@", e.reason);
            }
        });
        SLLog(@"SL-MOMO: 当前口令词=%@", SLTTSCommandWord());
        SLLog(@"SL-MOMO: #ball command ready");
    });
}
