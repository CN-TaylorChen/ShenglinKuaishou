// 设置持久化（v0.1.14）
// CN-TaylorChen | github.com/CN-TaylorChen
//
// 为什么需要：快手这个 App 里 -[NSUserDefaults standardUserDefaults] 写进去的值
// 重启后全部丢失（口令词已实测，v0.1.13 之前每次重启都回到 #tts）。
// 所以把 AWECA*/SL* 前缀的键额外镜像到沙盒里的 prefs.json：
//   启动最早期先把文件灌回 defaults（其它模块照旧读 defaults，不用改）。
//   之后每一次 setObject:/setBool:/setInteger:/removeObject: 都同步进镜像并落盘。

#import "SLPrefs.h"
#import "SLLog.h"
#import <objc/runtime.h>
#import <UIKit/UIKit.h>

static NSMutableDictionary *gSLPrefsMirror = nil;
static dispatch_queue_t gSLPrefsQueue = nil;

static NSString *SLPrefsDir(void) {
    NSString *docs = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    return [docs stringByAppendingPathComponent:@"ShenglinKuaishou"];
}

NSString *SLPrefsFilePath(void) {
    return [SLPrefsDir() stringByAppendingPathComponent:@"prefs.json"];
}

static BOOL SLPrefsKeyEligible(NSString *k) {
    if (![k isKindOfClass:[NSString class]] || !k.length) return NO;
    return [k hasPrefix:@"AWECA"] || [k hasPrefix:@"SL"];
}

static BOOL SLPrefsJSONSafe(id v) {
    return [v isKindOfClass:[NSString class]] || [v isKindOfClass:[NSNumber class]] ||
           [v isKindOfClass:[NSArray class]] || [v isKindOfClass:[NSDictionary class]];
}

static void SLPrefsSaveNow(void) {
    @autoreleasepool {
        NSMutableDictionary *safe = [NSMutableDictionary dictionary];
        @synchronized (gSLPrefsMirror) {
            [gSLPrefsMirror enumerateKeysAndObjectsUsingBlock:^(id k, id v, BOOL *stop) {
                if (SLPrefsKeyEligible(k) && SLPrefsJSONSafe(v)) safe[k] = v;
            }];
        }
        if (!safe.count) return;
        NSError *err = nil;
        NSData *data = [NSJSONSerialization dataWithJSONObject:safe options:0 error:&err];
        if (!data) {
            SLLog(@"PREFS 落盘失败 %@", err.localizedDescription);
            return;
        }
        [[NSFileManager defaultManager] createDirectoryAtPath:SLPrefsDir()
                                  withIntermediateDirectories:YES attributes:nil error:nil];
        if ([data writeToFile:SLPrefsFilePath() atomically:YES]) {
            SLLog(@"PREFS 落盘 %lu 项", (unsigned long)safe.count);
        } else {
            SLLog(@"PREFS 写文件失败 %@", SLPrefsFilePath());
        }
    }
}

void SLPrefsFlush(void) {
    SLPrefsSaveNow();
}

static void SLPrefsMarkDirty(void) {
    static dispatch_once_t once;
    static BOOL scheduled = NO;
    dispatch_once(&once, ^{
        gSLPrefsQueue = dispatch_queue_create("com.taylorchen.shenglinkuaishou.prefs", DISPATCH_QUEUE_SERIAL);
    });
    if (scheduled) return;
    scheduled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.30 * NSEC_PER_SEC)), gSLPrefsQueue, ^{
        scheduled = NO;
        SLPrefsSaveNow();
    });
}

static void SLPrefsRecord(NSString *key, id value) {
    if (!SLPrefsKeyEligible(key)) return;
    @synchronized (gSLPrefsMirror) {
        if (!gSLPrefsMirror) gSLPrefsMirror = [NSMutableDictionary dictionary];
        if (SLPrefsJSONSafe(value)) gSLPrefsMirror[key] = value;
        else [gSLPrefsMirror removeObjectForKey:key];
    }
    SLPrefsMarkDirty();
}

#pragma mark - 写入拦截

static IMP sSLPrefsOrigSetObject = NULL;
static IMP sSLPrefsOrigSetBool = NULL;
static IMP sSLPrefsOrigSetInteger = NULL;
static IMP sSLPrefsOrigSetFloat = NULL;
static IMP sSLPrefsOrigRemove = NULL;

static void hook_prefsSetObject(id self, SEL _cmd, id value, NSString *key) {
    if (sSLPrefsOrigSetObject) ((void (*)(id, SEL, id, id))sSLPrefsOrigSetObject)(self, _cmd, value, key);
    @try { SLPrefsRecord(key, value); } @catch (NSException *e) {}
}

static void hook_prefsSetBool(id self, SEL _cmd, BOOL value, NSString *key) {
    if (sSLPrefsOrigSetBool) ((void (*)(id, SEL, BOOL, id))sSLPrefsOrigSetBool)(self, _cmd, value, key);
    @try { SLPrefsRecord(key, @(value)); } @catch (NSException *e) {}
}

static void hook_prefsSetInteger(id self, SEL _cmd, NSInteger value, NSString *key) {
    if (sSLPrefsOrigSetInteger) ((void (*)(id, SEL, NSInteger, id))sSLPrefsOrigSetInteger)(self, _cmd, value, key);
    @try { SLPrefsRecord(key, @(value)); } @catch (NSException *e) {}
}

static void hook_prefsSetFloat(id self, SEL _cmd, float value, NSString *key) {
    if (sSLPrefsOrigSetFloat) ((void (*)(id, SEL, float, id))sSLPrefsOrigSetFloat)(self, _cmd, value, key);
    @try { SLPrefsRecord(key, @(value)); } @catch (NSException *e) {}
}

static void hook_prefsRemove(id self, SEL _cmd, NSString *key) {
    if (sSLPrefsOrigRemove) ((void (*)(id, SEL, id))sSLPrefsOrigRemove)(self, _cmd, key);
    @try {
        if (SLPrefsKeyEligible(key)) {
            @synchronized (gSLPrefsMirror) { [gSLPrefsMirror removeObjectForKey:key]; }
            SLPrefsMarkDirty();
        }
    } @catch (NSException *e) {}
}

static void SLPrefsSwizzle(Class cls, SEL sel, IMP replacement, IMP *store) {
    if (!cls || !sel) return;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    if (*store) return;
    *store = method_getImplementation(m);
    method_setImplementation(m, replacement);
}

void SLPrefsInstall(void) {
    @autoreleasepool {
        // ① 文件 → defaults（必须在其它模块读 defaults 之前）
        NSData *data = [NSData dataWithContentsOfFile:SLPrefsFilePath()];
        NSDictionary *dict = nil;
        if (data.length) {
            id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([obj isKindOfClass:[NSDictionary class]]) dict = obj;
        }
        if (dict.count) {
            gSLPrefsMirror = [dict mutableCopy];
            NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
            NSUInteger n = 0;
            for (id k in dict) {
                if (!SLPrefsKeyEligible(k)) continue;
                id v = dict[k];
                if (!SLPrefsJSONSafe(v)) continue;
                [d setObject:v forKey:k];
                n++;
            }
            [d synchronize];
            SLLog(@"PREFS restore %lu key(s) <- prefs.json", (unsigned long)n);
        } else {
            gSLPrefsMirror = [NSMutableDictionary dictionary];
            SLLog(@"PREFS empty (first run)");
        }

        // ② 拦截写入并镜像。
        // NSUserDefaults 是类簇，标准单例的运行时类才是真正实现所在的类，必须挂它。
        Class cls = object_getClass([NSUserDefaults standardUserDefaults]);
        SLPrefsSwizzle(cls, @selector(setObject:forKey:), (IMP)hook_prefsSetObject, &sSLPrefsOrigSetObject);
        SLPrefsSwizzle(cls, @selector(setBool:forKey:), (IMP)hook_prefsSetBool, &sSLPrefsOrigSetBool);
        SLPrefsSwizzle(cls, @selector(setInteger:forKey:), (IMP)hook_prefsSetInteger, &sSLPrefsOrigSetInteger);
        SLPrefsSwizzle(cls, @selector(setFloat:forKey:), (IMP)hook_prefsSetFloat, &sSLPrefsOrigSetFloat);
        SLPrefsSwizzle(cls, @selector(removeObjectForKey:), (IMP)hook_prefsRemove, &sSLPrefsOrigRemove);
        SLLog(@"PREFS hook %@ set=%d bool=%d int=%d float=%d rm=%d",
              NSStringFromClass(cls),
              sSLPrefsOrigSetObject != NULL, sSLPrefsOrigSetBool != NULL,
              sSLPrefsOrigSetInteger != NULL, sSLPrefsOrigSetFloat != NULL,
              sSLPrefsOrigRemove != NULL);

        // ②.5 v0.1.22：快手（加固包）有时在启动后一两秒又把 defaults 域重置一遍，
        // 我们早期灌进去的音色/口令/滑杆就被清空 —— 表现为「设置里好多选项被重置」。
        // 这里晚一拍再补一次：只补「当前为空」的键，用户新改的值不动。回到前台也补一次。
        static void (^reapply)(void) = ^{
            NSUserDefaults *dd = [NSUserDefaults standardUserDefaults];
            NSDictionary *snap = nil;
            @synchronized (gSLPrefsMirror) { snap = [gSLPrefsMirror copy]; }
            NSInteger n = 0;
            for (id k in snap) {
                id v = snap[k];
                id cur = [dd objectForKey:k];
                BOOL empty = !cur || ([cur isKindOfClass:[NSString class]] && [cur length] == 0);
                if (!empty) continue;
                [dd setObject:v forKey:k];
                n++;
            }
            if (n) {
                [dd synchronize];
                SLLog(@"PREFS 补写 %ld 项（启动后被重置的键）", (long)n);
            }
        };
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ reapply(); });
        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                          object:nil queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(NSNotification *n) { reapply(); }];

        // ③ 进后台/退出前兜一次，防止 debounce 还没跑到就被杀
        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidEnterBackgroundNotification
                                                          object:nil queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(NSNotification *n) { SLPrefsSaveNow(); }];
    }
}
