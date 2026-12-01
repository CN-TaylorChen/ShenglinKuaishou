//
//  SLAuditionPanel.m
//  照抄陌陌版 SLTTSAuditionPanel 的交互（卡片 + 圆形播放键 + 波形 + 三按钮），
//  只把播放源换成 TTS 产物本身（m4a，AVAudioPlayer 直接能播），不再套 AMR。
//

#import "SLAuditionPanel.h"
#import "AWECAUtils.h"
#import "SLEntry.h"
#import "SLLog.h"
#import <AVFoundation/AVFoundation.h>
#import <QuartzCore/QuartzCore.h>
#import <math.h>

static NSString *const kSLPreviewKey = @"SLTTSPreview";
@class SLAuditionViewController;
static SLAuditionViewController *sSLPanel = nil;

static NSString *SLTimeText(double t) {
    if (t < 0 || !isfinite(t)) t = 0;
    int m = (int)(t / 60.0);
    int s = (int)(t + 0.5) - m * 60;
    if (s >= 60) { s = 0; m++; }
    return [NSString stringWithFormat:@"%d:%02d", m, s];
}

#pragma mark - 声波条

@interface SLWaveBars : UIView
@property (nonatomic, assign) CGFloat progress;
@end

@implementation SLWaveBars {
    NSMutableArray<UIView *> *_bars;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _bars = [NSMutableArray array];
        self.userInteractionEnabled = NO;
        self.backgroundColor = [UIColor clearColor];
        for (NSInteger i = 0; i < 34; i++) {
            UIView *b = [[UIView alloc] initWithFrame:CGRectZero];
            b.backgroundColor = [UIColor colorWithWhite:0.78 alpha:1];
            [_bars addObject:b];
            [self addSubview:b];
        }
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    NSUInteger n = _bars.count;
    if (n == 0 || w < 4 || h < 4) return;
    CGFloat gap = 2.0;
    CGFloat bw = MAX(0.8, (w - gap * (CGFloat)(n - 1)) / (CGFloat)n);
    for (NSUInteger i = 0; i < n; i++) {
        double a = sin((double)i * 0.62) * 0.32 + sin((double)i * 1.37 + 1.1) * 0.22;
        double ratio = 0.5 + a;
        if (ratio < 0.14) ratio = 0.14;
        if (ratio > 1.0) ratio = 1.0;
        CGFloat bh = MAX(3.0, (CGFloat)ratio * h);
        UIView *b = _bars[i];
        b.frame = CGRectMake((CGFloat)i * (bw + gap), (h - bh) / 2.0, bw, bh);
        b.layer.cornerRadius = MIN(bw, 4.0) / 2.0;
    }
    [self sl_recolor];
}

- (void)setProgress:(CGFloat)progress {
    _progress = progress;
    [self sl_recolor];
}

- (void)sl_recolor {
    CGFloat p = MAX(0.0, MIN(1.0, _progress));
    UIColor *on = [UIColor systemTealColor];
    UIColor *off = [UIColor colorWithWhite:0.78 alpha:1];
    NSUInteger n = _bars.count;
    for (NSUInteger i = 0; i < n; i++) {
        double edge = ((double)i + 0.5) / (double)n;
        _bars[i].backgroundColor = edge <= p ? on : off;
    }
}

@end

#pragma mark - 控制器

@interface SLAuditionViewController : UIViewController <AVAudioPlayerDelegate>
@property (nonatomic, copy) NSString *audioPath;
@property (nonatomic, copy) NSString *bodyText;
@property (nonatomic, assign) double duration;
@property (nonatomic, copy) void (^onUse)(void);
@property (nonatomic, copy) void (^onCancel)(void);
@property (nonatomic, copy) void (^onRetry)(void);
@property (nonatomic, strong) AVAudioPlayer *player;
@property (nonatomic, strong) NSTimer *ticker;
@property (nonatomic, strong) SLWaveBars *wave;
@property (nonatomic, weak) UILabel *hint;
@property (nonatomic, weak) UILabel *cur;
@property (nonatomic, weak) UILabel *total;
@property (nonatomic, weak) UIButton *playButton;
@end

@implementation SLAuditionViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor clearColor];
    UIColor *tint = [UIColor systemTealColor];

    CGFloat cardW = MIN(300.0, self.view.bounds.size.width - 40.0);
    CGFloat cardH = 292.0;
    UIView *card = [[UIView alloc] initWithFrame:CGRectMake((self.view.bounds.size.width - cardW) / 2.0,
                                                          (self.view.bounds.size.height - cardH) / 2.0,
                                                          cardW, cardH)];
    card.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin |
                            UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
    card.layer.cornerRadius = 24.0;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    card.layer.shadowColor = [UIColor blackColor].CGColor;
    card.layer.shadowOpacity = 0.24;
    card.layer.shadowRadius = 28.0;
    card.layer.shadowOffset = CGSizeMake(0, 12);
    [self.view addSubview:card];

    UIVisualEffectView *glass = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial]];
    glass.frame = card.bounds;
    glass.layer.cornerRadius = 24.0;
    glass.layer.cornerCurve = kCACornerCurveContinuous;
    glass.clipsToBounds = YES;
    [card addSubview:glass];

    CGFloat ix = 18.0;
    CGFloat cw = cardW - ix * 2.0;

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(ix, 18, cw, 20)];
    title.text = @"试听 AI 语音";
    title.font = [UIFont systemFontOfSize:15.5 weight:UIFontWeightSemibold];
    [card addSubview:title];

    UILabel *body = [[UILabel alloc] initWithFrame:CGRectMake(ix, 40, cw, 16)];
    NSString *t = self.bodyText.length > 26 ? [[self.bodyText substringToIndex:26] stringByAppendingString:@"…"] : self.bodyText;
    body.text = t.length ? t : @"没有文字内容";
    body.font = [UIFont systemFontOfSize:12];
    body.textColor = [UIColor secondaryLabelColor];
    [card addSubview:body];

    UIView *playerBox = [[UIView alloc] initWithFrame:CGRectMake(ix, 68, cw, 74)];
    playerBox.backgroundColor = [UIColor colorWithWhite:0.5 alpha:0.08];
    playerBox.layer.cornerRadius = 16.0;
    playerBox.layer.cornerCurve = kCACornerCurveContinuous;
    [card addSubview:playerBox];

    UIButton *play = [UIButton buttonWithType:UIButtonTypeCustom];
    play.frame = CGRectMake(12, 14, 46, 46);
    play.backgroundColor = tint;
    play.tintColor = [UIColor whiteColor];
    play.layer.cornerRadius = 23.0;
    play.layer.cornerCurve = kCACornerCurveContinuous;
    [play setImage:[UIImage systemImageNamed:@"play.fill"] forState:UIControlStateNormal];
    play.imageView.contentMode = UIViewContentModeScaleAspectFit;
    [play addTarget:self action:@selector(sl_tap) forControlEvents:UIControlEventTouchUpInside];
    [playerBox addSubview:play];
    self.playButton = play;

    CGFloat waveX = 70.0;
    CGFloat waveW = cw - waveX - 14.0;
    SLWaveBars *wave = [[SLWaveBars alloc] initWithFrame:CGRectMake(waveX, 15, waveW, 26)];
    [playerBox addSubview:wave];
    self.wave = wave;

    UILabel *cur = [[UILabel alloc] initWithFrame:CGRectMake(waveX, 44, 56, 14)];
    cur.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightMedium];
    cur.textColor = [UIColor secondaryLabelColor];
    cur.text = @"0:00";
    [playerBox addSubview:cur];
    self.cur = cur;

    UILabel *total = [[UILabel alloc] initWithFrame:CGRectMake(waveX + waveW - 64, 44, 64, 14)];
    total.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightMedium];
    total.textColor = [UIColor secondaryLabelColor];
    total.textAlignment = NSTextAlignmentRight;
    total.text = SLTimeText(self.duration);
    [playerBox addSubview:total];
    self.total = total;

    UILabel *hint = [[UILabel alloc] initWithFrame:CGRectMake(ix, 148, cw, 14)];
    hint.font = [UIFont systemFontOfSize:11.5];
    hint.textColor = [UIColor systemOrangeColor];
    hint.hidden = YES;
    [card addSubview:hint];
    self.hint = hint;

    UIButton *use = [UIButton buttonWithType:UIButtonTypeCustom];
    use.frame = CGRectMake(ix, 168, cw, 46);
    [use setTitle:@"用这条，去录音" forState:UIControlStateNormal];
    use.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    use.backgroundColor = tint;
    [use setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    use.layer.cornerRadius = 14.0;
    use.layer.cornerCurve = kCACornerCurveContinuous;
    [use addTarget:self action:@selector(sl_use) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:use];

    CGFloat halfW = (cw - 10.0) / 2.0;
    UIButton *retry = [UIButton buttonWithType:UIButtonTypeCustom];
    retry.frame = CGRectMake(ix, 224, halfW, 42);
    [retry setTitle:@"重新合成" forState:UIControlStateNormal];
    retry.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightMedium];
    [retry setTitleColor:tint forState:UIControlStateNormal];
    retry.backgroundColor = [tint colorWithAlphaComponent:0.13];
    retry.layer.cornerRadius = 12.0;
    [retry addTarget:self action:@selector(sl_retry) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:retry];

    UIButton *cancel = [UIButton buttonWithType:UIButtonTypeCustom];
    cancel.frame = CGRectMake(ix + halfW + 10.0, 224, halfW, 42);
    [cancel setTitle:@"取消" forState:UIControlStateNormal];
    cancel.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightMedium];
    [cancel setTitleColor:[UIColor secondaryLabelColor] forState:UIControlStateNormal];
    cancel.backgroundColor = [UIColor colorWithWhite:0.5 alpha:0.13];
    cancel.layer.cornerRadius = 12.0;
    [cancel addTarget:self action:@selector(sl_cancel) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:cancel];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self sl_play];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self.ticker invalidate];
    self.ticker = nil;
    [self.player stop];
    self.player = nil;
}

- (void)sl_play {
    if (!self.audioPath.length) { self.hint.hidden = NO; self.hint.text = @"没有音频"; return; }
    AVAudioSession *s = [AVAudioSession sharedInstance];
    [s setCategory:AVAudioSessionCategoryPlayback withOptions:AVAudioSessionCategoryOptionDuckOthers error:nil];
    [s setActive:YES error:nil];

    if (!self.player) {
        NSError *err = nil;
        self.player = [[AVAudioPlayer alloc] initWithContentsOfURL:[NSURL fileURLWithPath:self.audioPath] error:&err];
        if (!self.player) {
            SLLog(@"AUDITION 打不开 %@ (%@)", self.audioPath.lastPathComponent, err.localizedDescription ?: @"");
            self.hint.hidden = NO;
            self.hint.text = @"这条播不出来，可以「重新合成」";
            return;
        }
        self.player.delegate = self;
        [self.player prepareToPlay];
        SLLog(@"AUDITION ready %@ dur=%.2f", self.audioPath.lastPathComponent, self.player.duration);
        if (self.player.duration > 0) self.total.text = SLTimeText(self.player.duration);
    }
    self.hint.hidden = YES;
    if (![self.player play]) {
        self.hint.hidden = NO;
        self.hint.text = @"这条播不出来，可以「重新合成」";
        SLLog(@"AUDITION play=NO");
        return;
    }
    [self.playButton setImage:[UIImage systemImageNamed:@"pause.fill"] forState:UIControlStateNormal];
    [self.ticker invalidate];
    __weak typeof(self) ws = self;
    self.ticker = [NSTimer scheduledTimerWithTimeInterval:0.05 repeats:YES block:^(NSTimer *tt) {
        double d = ws.player.duration > 0 ? ws.player.duration : 1.0;
        double p = ws.player.currentTime / d;
        ws.wave.progress = p;
        ws.cur.text = SLTimeText(ws.player.currentTime);
        ws.total.text = SLTimeText(d);
    }];
}

- (void)sl_tap {
    if (self.player.isPlaying) {
        [self.player pause];
        [self.ticker invalidate];
        [self.playButton setImage:[UIImage systemImageNamed:@"play.fill"] forState:UIControlStateNormal];
        return;
    }
    if (self.player && self.player.duration > 0 && self.player.currentTime >= self.player.duration - 0.05) {
        self.player.currentTime = 0;
    }
    [self sl_play];
}

- (void)audioPlayerDidFinishPlaying:(AVAudioPlayer *)player successfully:(BOOL)flag {
    [self.ticker invalidate];
    self.ticker = nil;
    self.wave.progress = 0;
    self.cur.text = @"0:00";
    [self.playButton setImage:[UIImage systemImageNamed:@"play.fill"] forState:UIControlStateNormal];
}

- (void)sl_close:(void (^)(void))cb {
    [self dismissViewControllerAnimated:YES completion:^{
        if (sSLPanel == self) sSLPanel = nil;
        SLRefreshFloatButton();
        if (cb) cb();
    }];
}

- (void)sl_use { [self sl_close:self.onUse]; }
- (void)sl_cancel { [self sl_close:self.onCancel]; }
- (void)sl_retry { [self sl_close:self.onRetry]; }

@end

#pragma mark - 入口

@implementation SLAuditionPanel

+ (BOOL)isEnabled {
    id v = [[NSUserDefaults standardUserDefaults] objectForKey:kSLPreviewKey];
    return v ? [v boolValue] : YES;
}

+ (void)setEnabled:(BOOL)on {
    [[NSUserDefaults standardUserDefaults] setBool:on forKey:kSLPreviewKey];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

+ (BOOL)isShowing {
    return sSLPanel != nil && sSLPanel.presentingViewController != nil;
}

+ (void)presentWithAudioPath:(NSString *)path
                    duration:(double)duration
                        text:(NSString *)text
                       onUse:(void (^)(void))onUse
                    onCancel:(void (^)(void))onCancel
                     onRetry:(void (^)(void))onRetry {
    if (!path.length) {
        if (onUse) onUse();
        return;
    }
    if (![self isEnabled]) {
        SLLog(@"AUDITION 试听开关关闭，直接装填");
        if (onUse) onUse();
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *top = [AWECAUtils topViewController];
        if (!top || top.presentedViewController) {
            SLLog(@"AUDITION 顶层不可用，跳过试听");
            if (onUse) onUse();
            return;
        }
        SLAuditionViewController *vc = [[SLAuditionViewController alloc] init];
        vc.audioPath = path;
        vc.bodyText = text;
        vc.duration = duration;
        vc.onUse = onUse;
        vc.onCancel = onCancel;
        vc.onRetry = onRetry;
        vc.modalPresentationStyle = UIModalPresentationOverFullScreen;
        vc.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
        sSLPanel = vc;
        [top presentViewController:vc animated:YES completion:^{
            SLRaiseFloatButton();
            SLFloatSetStateQuiet(SLFloatStateReady);
        }];
        SLLog(@"AUDITION 弹出试听 %@ %.2fs", path.lastPathComponent, duration);
    });
}

+ (void)stopAndDismiss {
    dispatch_async(dispatch_get_main_queue(), ^{
        SLAuditionViewController *vc = sSLPanel;
        if (!vc || !vc.presentingViewController) return;
        [vc dismissViewControllerAnimated:YES completion:nil];
        sSLPanel = nil;
    });
}

@end
