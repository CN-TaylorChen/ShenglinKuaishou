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


// v0.1.7：带文字的口令 —— #tts 文字  这类没法当「结尾 token」精确匹配，
// 用「结束符 # 或 ; 或换行」收尾，命中后把整段口令（含正文）一起回删。
//   #tts 你好#      合成「你好」，装填并弹试听
//   #听 / #试听     只听槽位里现有那条
static BOOL SLBallHandleTextCommand(id obj, NSString *raw, NSString *scan) {
    NSArray<NSString *> *prefixes = @[@"#tts ", @"#语音 ", @"#合成 "];
    for (NSString *pfx in prefixes) {
        NSRange r = [scan rangeOfString:pfx options:(NSBackwardsSearch | NSCaseInsensitiveSearch)];
        if (r.location == NSNotFound) continue;
        // 正文必须已经「收尾」，否则用户还在打字
        NSString *tail = [scan substringFromIndex:NSMaxRange(r)];
        if (!([tail hasSuffix:@"#"] || [tail hasSuffix:@";"] || [tail hasSuffix:@"\n"])) return NO;
        NSString *text = [tail stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (text.length) text = [text substringToIndex:text.length - 1];   // 去掉结束符
        text = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSUInteger del = raw.length - r.location;
        sSLBallBusy = YES;
        @try {
            if (!SLBallErase(obj, del)) {
                if ([obj isKindOfClass:[UITextField class]]) ((UITextField *)obj).text = @"";
                else if ([obj isKindOfClass:[UITextView class]]) ((UITextView *)obj).text = @"";
            }
            SLLog(@"SL-MOMO: #tts command textLen=%lu", (unsigned long)text.length);
            if (text.length) SLQuickTTSFromText(text);
        } @finally {
            sSLBallBusy = NO;
        }
        return YES;
    }

    // #听 / #试听：结尾 token，直接试听槽位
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

    NSString *scan = [raw stringByReplacingOccurrencesOfString:@"＃" withString:@"#"];
    if (SLBallHandleTextCommand(obj, raw, scan)) return;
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
        SLLog(@"SL-MOMO: #ball command ready");
    });
}
