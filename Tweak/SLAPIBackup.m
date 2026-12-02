#import "SLAPIBackup.h"
#import "AWECATTSManager.h"
#import "AWECATOSUploader.h"
#import "AWECAUtils.h"
#import "SLPrefs.h"

static NSString *const kSLBackupSchema = @"shenglinmomo.api.backup";   // 兼容老文件，别改名
static const NSInteger kSLBackupVersion = 2;

// 白名单（v0.1.26）：从「固定字段表」改成「前缀遍历」，
// 以后新增设置键不用再回来改这份表。
static NSArray<NSString *> *SLBackupPrefixes(void) {
    return @[@"AWEC", @"SL"];
}

// 明确不备份的键：音色库 / 语音包这类大块数据，几十 MB 塞进 JSON 没意义
static NSArray<NSString *> *SLBackupExcluded(void) {
    return @[@"AWECFishVoices", @"AWECFishEmotionAll", @"AWECFishEmotionNotes",
             @"SLVoicePacks", @"SLVoicePackCache"];
}

static NSInteger SLBackupStringLimit(void) { return 12000; }

static BOOL SLBackupKeyAllowed(NSString *key) {
    if (!key.length) return NO;
    if ([SLBackupExcluded() containsObject:key]) return NO;
    for (NSString *p in SLBackupPrefixes()) {
        if ([key hasPrefix:p]) return YES;
    }
    return NO;
}

// NSUserDefaults 里的值转成能进 JSON 的形态；转不了（data/date/超大字符串）返回 nil
static id SLBackupJSONSafe(id v) {
    if (!v || v == [NSNull null]) return nil;
    if ([v isKindOfClass:[NSString class]]) {
        NSString *s = (NSString *)v;
        return s.length > (NSUInteger)SLBackupStringLimit() ? nil : s;
    }
    if ([v isKindOfClass:[NSNumber class]]) return v;
    if ([v isKindOfClass:[NSArray class]] || [v isKindOfClass:[NSDictionary class]]) {
        if (![NSJSONSerialization isValidJSONObject:v]) return nil;
        NSData *d = [NSJSONSerialization dataWithJSONObject:v options:0 error:NULL];
        if (!d || d.length > (NSUInteger)SLBackupStringLimit()) return nil;
        return v;
    }
    return nil;
}

// 类型标记：s 字符串 / b 布尔 / n 数字 / a 数组 / d 字典
static NSString *SLBackupTypeOf(id v) {
    if ([v isKindOfClass:[NSString class]]) return @"s";
    if ([v isKindOfClass:[NSNumber class]]) {
        const char *t = [v objCType];
        if (t && (t[0] == 'c' || t[0] == 'B')) return @"b";
        return @"n";
    }
    if ([v isKindOfClass:[NSArray class]]) return @"a";
    if ([v isKindOfClass:[NSDictionary class]]) return @"d";
    return @"s";
}

static NSString *SLBackupDirPath(void) {
    NSString *docs = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    return [docs stringByAppendingPathComponent:@"ShenglinKuaishou/backup"];
}

@implementation SLAPIBackup

+ (NSDictionary *)snapshot {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    NSDictionary *all = [d dictionaryRepresentation];
    NSMutableDictionary *items = [NSMutableDictionary dictionary];
    NSMutableDictionary *types = [NSMutableDictionary dictionary];

    for (NSString *key in all) {
        if (!SLBackupKeyAllowed(key)) continue;
        id safe = SLBackupJSONSafe(all[key]);
        if (!safe) continue;
        items[key] = safe;
        types[key] = SLBackupTypeOf(safe);
    }

    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"yyyy-MM-dd HH:mm";
    return @{
        @"schema": kSLBackupSchema,
        @"version": @(kSLBackupVersion),
        @"app": @"ShenglinKuaishou",
        @"savedAt": [df stringFromDate:[NSDate date]],
        @"items": items,
        @"types": types,
    };
}

+ (NSInteger)sl_filledCountInSnapshot:(NSDictionary *)snap {
    NSDictionary *items = snap[@"items"];
    if (![items isKindOfClass:[NSDictionary class]]) return 0;
    NSInteger n = 0;
    for (NSString *key in items) {
        id v = items[key];
        if (v == [NSNull null]) continue;
        if ([v isKindOfClass:[NSString class]]) {
            if ([v length] > 0) n++;
        } else {
            n++;
        }
    }
    return n;
}

+ (NSString *)summaryOfSnapshot:(NSDictionary *)snap {
    if (![snap isKindOfClass:[NSDictionary class]]) return @"文件内容不是有效的备份";
    NSInteger n = [self sl_filledCountInSnapshot:snap];
    NSString *at = [snap[@"savedAt"] isKindOfClass:[NSString class]] ? snap[@"savedAt"] : @"未知时间";
    return [NSString stringWithFormat:@"共 %ld 项设置 · 备份于 %@", (long)n, at];
}

+ (NSString *)exportToFileError:(NSString **)err {
    NSDictionary *snap = [self snapshot];
    NSError *jsonErr = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:snap
                                                   options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys
                                                     error:&jsonErr];
    if (!data) {
        if (err) *err = jsonErr.localizedDescription ?: @"生成备份内容失败";
        return nil;
    }

    NSError *dirErr = nil;
    NSString *dir = SLBackupDirPath();
    if (![[NSFileManager defaultManager] createDirectoryAtPath:dir
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:&dirErr]) {
        if (err) *err = dirErr.localizedDescription ?: @"创建备份目录失败";
        return nil;
    }

    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"yyyyMMdd-HHmmss";
    NSString *name = [NSString stringWithFormat:@"sl-backup-%@.json", [df stringFromDate:[NSDate date]]];
    NSString *path = [dir stringByAppendingPathComponent:name];

    NSError *writeErr = nil;
    if (![data writeToFile:path options:NSDataWritingAtomic error:&writeErr]) {
        if (err) *err = writeErr.localizedDescription ?: @"写入备份文件失败";
        return nil;
    }
    return path;
}

+ (NSDictionary *)readFileAtURL:(NSURL *)url error:(NSString **)err {
    if (!url) {
        if (err) *err = @"没有选中文件";
        return nil;
    }
    BOOL scoped = [url startAccessingSecurityScopedResource];
    NSData *data = [NSData dataWithContentsOfURL:url options:0 error:NULL];
    if (scoped) [url stopAccessingSecurityScopedResource];

    if (!data.length) {
        if (err) *err = @"文件读不出来（可能是空的或没有访问权限）";
        return nil;
    }
    NSError *jsonErr = nil;
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonErr];
    if (![obj isKindOfClass:[NSDictionary class]]) {
        if (err) *err = @"不是有效的备份文件（JSON 解析失败）";
        return nil;
    }
    NSDictionary *snap = (NSDictionary *)obj;
    if (![snap[@"schema"] isEqual:kSLBackupSchema]) {
        if (err) *err = @"不是声临的备份文件";
        return nil;
    }
    NSInteger ver = [snap[@"version"] respondsToSelector:@selector(integerValue)] ? [snap[@"version"] integerValue] : 0;
    if (ver > kSLBackupVersion) {
        if (err) *err = @"备份文件来自更新的版本，请升级后再还原";
        return nil;
    }
    if (![snap[@"items"] isKindOfClass:[NSDictionary class]]) {
        if (err) *err = @"备份文件缺少内容";
        return nil;
    }
    return snap;
}

+ (BOOL)applySnapshot:(NSDictionary *)snap error:(NSString **)err {
    if (![snap isKindOfClass:[NSDictionary class]] || ![snap[@"items"] isKindOfClass:[NSDictionary class]]) {
        if (err) *err = @"备份内容不完整";
        return NO;
    }
    NSDictionary *items = snap[@"items"];
    NSDictionary *types = [snap[@"types"] isKindOfClass:[NSDictionary class]] ? snap[@"types"] : nil;
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    NSInteger applied = 0;

    for (NSString *key in items) {
        if (!SLBackupKeyAllowed(key)) continue;          // 白名单外的一律不写
        id v = items[key];
        if (!v || v == [NSNull null]) continue;          // 文件里没这项：保留本机原值

        NSString *t = types[key];
        if (!t.length) {                                 // v1 老文件没有 types：按值猜
            if ([v isKindOfClass:[NSNumber class]]) t = @"b";
            else if ([v isKindOfClass:[NSString class]]) t = @"s";
            else if ([v isKindOfClass:[NSArray class]]) t = @"a";
            else if ([v isKindOfClass:[NSDictionary class]]) t = @"d";
        }

        if ([t isEqualToString:@"b"]) {
            if ([v isKindOfClass:[NSNumber class]] || [v isKindOfClass:[NSString class]]) {
                [d setBool:[v boolValue] forKey:key];
                applied++;
            }
        } else if ([t isEqualToString:@"n"]) {
            if ([v isKindOfClass:[NSNumber class]]) {
                [d setObject:v forKey:key];   // setObject 会被 SLPrefs 镜像，setDouble 不会
                applied++;
            }
        } else if ([t isEqualToString:@"a"] || [t isEqualToString:@"d"]) {
            if ([v isKindOfClass:[NSArray class]] || [v isKindOfClass:[NSDictionary class]]) {
                [d setObject:v forKey:key];
                applied++;
            }
        } else if ([v isKindOfClass:[NSString class]]) {
            [d setObject:v forKey:key];
            applied++;
        }
    }
    [d synchronize];

    if (applied == 0) {
        if (err) *err = @"文件里没有可还原的项";
        return NO;
    }
    [[AWECATTSManager shared] loadConfig];   // 同步回内存，界面重排后立刻生效
    // v0.1.2：导入的凭证立刻镜像到 Documents，避免 NSUserDefaults 域被重置后「导入白导了」
    [[AWECATTSManager shared] mirrorConfigToDisk];
    SLPrefsFlush();   // v0.1.26：全局设置还原后立刻落镜像，否则重启又被快手清空
    return YES;
}

@end
