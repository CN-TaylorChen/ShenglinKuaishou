#import "SLBackupActions.h"
#import "SLAPIBackup.h"
#import "AWECAUtils.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@interface SLBackupActions () <UIDocumentPickerDelegate>
@property (nonatomic, weak) UIViewController *host;
@property (nonatomic, copy) void (^completion)(BOOL ok);
@end

@implementation SLBackupActions

// 选择器会把 delegate 弱引用，必须自己抓住，否则回调前就被回收
static SLBackupActions *gSLBackupRunner = nil;

+ (void)exportFrom:(UIViewController *)host {
    if (!host) return;
    NSString *err = nil;
    NSString *path = [SLAPIBackup exportToFileError:&err];
    if (!path.length) {
        [AWECAUtils showToast:[NSString stringWithFormat:@"导出失败：%@", err ?: @"未知原因"] duration:2.4];
        return;
    }

    UIActivityViewController *ac =
        [[UIActivityViewController alloc] initWithActivityItems:@[[NSURL fileURLWithPath:path]]
                                          applicationActivities:nil];
    if (ac.popoverPresentationController) {
        ac.popoverPresentationController.sourceView = host.view;
        ac.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(host.view.bounds),
                                                                 CGRectGetMidY(host.view.bounds), 1, 1);
    }
    [host presentViewController:ac animated:YES completion:nil];
}

+ (void)restoreFrom:(UIViewController *)host completion:(void (^)(BOOL ok))completion {
    if (!host) return;
    SLBackupActions *runner = [[SLBackupActions alloc] init];
    runner.host = host;
    runner.completion = completion;
    gSLBackupRunner = runner;   // 保活到回调结束

    UIDocumentPickerViewController *p =
        [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeJSON] asCopy:YES];
    p.delegate = runner;
    p.allowsMultipleSelection = NO;
    [host presentViewController:p animated:YES completion:nil];
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
    (void)controller;
    gSLBackupRunner = nil;
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    (void)controller;
    NSURL *url = urls.firstObject;
    UIViewController *host = self.host;
    void (^done)(BOOL) = self.completion;
    if (!url || !host) { gSLBackupRunner = nil; return; }

    NSString *err = nil;
    NSDictionary *snap = [SLAPIBackup readFileAtURL:url error:&err];
    if (!snap) {
        [AWECAUtils showToast:[NSString stringWithFormat:@"还原失败：%@", err ?: @"文件无法识别"] duration:2.4];
        gSLBackupRunner = nil;
        return;
    }

    NSString *msg = [NSString stringWithFormat:@"%@\n同名的设置项会被覆盖，文件里没有的项保持本机值",
                     [SLAPIBackup summaryOfSnapshot:snap]];
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"还原全部设置"
                                                               message:msg
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:^(UIAlertAction *a) {
        gSLBackupRunner = nil;
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"还原" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        NSString *applyErr = nil;
        BOOL ok = [SLAPIBackup applySnapshot:snap error:&applyErr];
        [AWECAUtils showToast:ok ? @"设置已还原"
                                : [NSString stringWithFormat:@"还原失败：%@", applyErr ?: @"未知原因"]
                             duration:2.0];
        if (done) done(ok);
        gSLBackupRunner = nil;
    }]];
    [host presentViewController:ac animated:YES completion:nil];
}

@end
