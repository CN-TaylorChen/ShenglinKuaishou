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
NSString *SLTTSCommandWord(void) {
    NSString *w = [[NSUserDefaults standardUserDefaults] objectForKey:@"SLTTSCommandWord"];
    if (!w.length) w = @"#tts";
    return w;
}

// 命中口令则返回要合成的文字，否则 nil
static NSString *SLCommandText(NSString *raw) {
    if (!raw.length) return nil;
    NSString *scan = [raw stringByReplacingOccurrencesOfString:@"＃" withString:@"#"];
    NSString *trim = [scan stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *word = SLTTSCommandWord();
    if (trim.length < word.length + 1) return nil;
    if (![[trim lowercaseString] hasPrefix:[word lowercaseString]]) return nil;
    NSString *tail = [trim substringFromIndex:word.length];
    tail = [tail stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    while (tail.length && ([tail hasPrefix:@":"] || [tail hasPrefix:@"："])) {
        tail = [[tail substringFromIndex:1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    }
    return tail.length ? tail : nil;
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
    for (int i = 0; i < 3 && anc; i++, anc = anc.superview) {
        if (![hit isDescendantOfView:anc]) continue;
        CGRect hr = [hit convertRect:hit.bounds toView:nil];
        CGRect ir = [input convertRect:input.bounds toView:nil];
        if (CGRectGetMidX(hr) >= CGRectGetMinX(ir) - 8) return YES;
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

static __weak UIView *sSLLastInputView = nil;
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
        if (event && event.type == UIEventTypeTouches && sSLLastInputView && !sSLSendingCommand) {
            NSString *raw = SLBallRawText(sSLLastInputView);
            if (SLCommandText(raw).length) {
                for (UITouch *t in event.allTouches) {
                    if (t.phase != UITouchPhaseEnded && t.phase != UITouchPhaseCancelled) continue;
                    UIWindow *w = t.window;
                    if (!w) continue;
                    CGPoint p = [t locationInView:w];
                    UIView *hit = [w hitTest:p withEvent:event];
                    if (!hit) continue;
                    BOOL sendish = SLLooksLikeSend(hit) || SLLooksLikeSendClass(hit) ||
                                   SLHitInInputBar(hit, sSLLastInputView);
                    SLLog(@"SL-MOMO: tap hit=%@ sendish=%d texts=%@",
                          NSStringFromClass([hit class]), sendish ? 1 : 0,
                          [(SLViewTexts(hit) ?: @"") stringByReplacingOccurrencesOfString:@"\n" withString:@" "]);
                    if (sendish && SLTakeOverCommand(sSLLastInputView, raw)) {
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
        if (sSLLastInputView && !sSLSendingCommand) {
            NSString *raw = SLBallRawText(sSLLastInputView);
            if (SLCommandText(raw).length) {
                UIView *v = [self isKindOfClass:[UIView class]] ? (UIView *)self : nil;
                BOOL sendish = SLLooksLikeSend(v) || SLLooksLikeSendClass(v) || SLHitInInputBar(v, sSLLastInputView);
                SLLog(@"SL-MOMO: ctlSend cls=%@ sel=%@ sendish=%d", NSStringFromClass([self class]),
                      NSStringFromSelector(action), sendish ? 1 : 0);
                if (sendish && SLTakeOverCommand(sSLLastInputView, raw)) return NO;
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
        if (sSLLastInputView) {
            NSString *raw = SLBallRawText(sSLLastInputView);
            if (SLCommandText(raw).length) {
                SLLog(@"SL-MOMO: sendAction sender=%@ texts=%@", NSStringFromClass([sender class]),
                      [(SLViewTexts((UIView *)sender) ?: @"") stringByReplacingOccurrencesOfString:@"\n" withString:@" "]);
                if (SLLooksLikeSend(sender) || SLLooksLikeSendClass(sender)) {
                    if (SLTakeOverCommand(sSLLastInputView, raw)) return NO;   // 吞掉这次发送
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

    sSLLastInputView = ([obj isKindOfClass:[UIView class]] ? (UIView *)obj : nil);
    NSString *scan = [raw stringByReplacingOccurrencesOfString:@"＃" withString:@"#"];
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
        // 发送拦截：UIApplication sendAction:to:from:forEvent: 是所有控件点击的总入口
        @try {
            SEL sendSel = @selector(sendAction:to:from:forEvent:);
            Method m = class_getInstanceMethod([UIApplication class], sendSel);
            if (m) {
                sSLOrigAppSend = method_getImplementation(m);
                method_setImplementation(m, (IMP)hook_appSendAction);
                SLLog(@"SL-MOMO: 发送拦截已挂 (sendAction)");
            }
            SEL ctlSel = @selector(sendAction:to:forEvent:);
            Method cm = class_getInstanceMethod([UIControl class], ctlSel);
            if (cm) {
                sSLOrigCtlSend = method_getImplementation(cm);
                method_setImplementation(cm, (IMP)hook_ctlSendAction);
                SLLog(@"SL-MOMO: 发送拦截已挂 (UIControl)");
            }
            SEL evSel = @selector(sendEvent:);
            Method em = class_getInstanceMethod([UIApplication class], evSel);
            if (em) {
                sSLOrigAppSendEvent = method_getImplementation(em);
                method_setImplementation(em, (IMP)hook_appSendEvent);
                SLLog(@"SL-MOMO: 发送拦截已挂 (sendEvent)");
            }
        } @catch (NSException *e) {
            SLLog(@"SL-MOMO: 发送拦截装配失败 %@", e.reason);
        }
        SLLog(@"SL-MOMO: 当前口令词=%@", SLTTSCommandWord());
        SLLog(@"SL-MOMO: #ball command ready");
    });
}
