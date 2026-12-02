// API 凭证分组设置页（v1.4.6 重设计）
// 旧版是 8 个输入框塞一个 UIAlertController：乱、Key 密文看不见。
// 新版：火山 / Fish / 高级（TOS + 识别资源 ID，默认折叠）三组，
// 每个 Key 右侧眼睛按钮一键明文，每组底部附获取指引。
// CN-TaylorChen | github.com/CN-TaylorChen

#import "AWECAAPISettingsController.h"
#import "AWECATTSManager.h"
#import "AWECATOSUploader.h"
#import "AWECAUtils.h"
#import "SLAlignBox.h"
#import "SLGlass.h"
#import "SLLog.h"
#import "SLAPIBackup.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>


#pragma mark - Fish 模型选项行（v0.1.25：每项一张独立圆角卡）

@interface SLFishModelOptionCell : UITableViewCell
@property (nonatomic, strong) UIView *card;
@property (nonatomic, strong) UILabel *name;
@property (nonatomic, strong) UILabel *note;
@property (nonatomic, strong) UIImageView *tick;
@end

@implementation SLFishModelOptionCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.contentView.backgroundColor = [UIColor clearColor];
        self.selectionStyle = UITableViewCellSelectionStyleNone;

        _card = [[UIView alloc] initWithFrame:CGRectZero];
        _card.backgroundColor = SLGlassCellColor();
        _card.layer.cornerRadius = 12.0;
        _card.layer.cornerCurve = kCACornerCurveContinuous;
        _card.layer.borderWidth = 0.8;
        _card.layer.borderColor = SLGlassHairlineColor().CGColor;
        [self.contentView insertSubview:_card atIndex:0];

        _name = [[UILabel alloc] initWithFrame:CGRectZero];
        _name.font = [UIFont systemFontOfSize:15];
        _name.textColor = [UIColor labelColor];
        [_card addSubview:_name];

        _note = [[UILabel alloc] initWithFrame:CGRectZero];
        _note.font = [UIFont systemFontOfSize:11];
        _note.textColor = [UIColor tertiaryLabelColor];
        [_card addSubview:_note];

        _tick = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"checkmark"]];
        _tick.tintColor = [UIColor systemBlueColor];
        _tick.contentMode = UIViewContentModeCenter;
        _tick.hidden = YES;
        [_card addSubview:_tick];
    }
    return self;
}

// 每张卡左右各缩进 20，上下留 3 的缝；相邻行加起来 6pt 间隔
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.contentView.bounds.size.width;
    CGFloat h = self.contentView.bounds.size.height;
    _card.frame = CGRectMake(20, 3, w - 40, h - 6);
    CGFloat cw = _card.bounds.size.width;
    _name.frame = CGRectMake(14, 7, cw - 60, 20);
    _note.frame = CGRectMake(14, 27, cw - 60, 15);
    _tick.frame = CGRectMake(cw - 34, (_card.bounds.size.height - 22) / 2.0, 22, 22);
}

@end

#pragma mark - 输入行 Cell（label + 输入框 + 眼睛按钮）

@interface AWECAAPIFieldCell : UITableViewCell
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UITextField *field;
@property (nonatomic, strong) UIButton *eyeBtn;
@property (nonatomic, copy) void (^onEyeToggle)(AWECAAPIFieldCell *cell);
@end

@implementation AWECAAPIFieldCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = [UIFont systemFontOfSize:14];
        _titleLabel.textColor = [UIColor secondaryLabelColor];
        [_titleLabel setTranslatesAutoresizingMaskIntoConstraints:NO];
        [self.contentView addSubview:_titleLabel];

        _field = [[UITextField alloc] init];
        _field.font = [UIFont monospacedSystemFontOfSize:13.5 weight:UIFontWeightRegular];
        _field.autocorrectionType = UITextAutocorrectionTypeNo;
        _field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        _field.clearButtonMode = UITextFieldViewModeWhileEditing;
        [_field setTranslatesAutoresizingMaskIntoConstraints:NO];
        [self.contentView addSubview:_field];

        _eyeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        _eyeBtn.titleLabel.font = [UIFont systemFontOfSize:12];
        [_eyeBtn setTitle:@"显示" forState:UIControlStateNormal];
        [_eyeBtn setTranslatesAutoresizingMaskIntoConstraints:NO];
        [_eyeBtn addTarget:self action:@selector(aweca_toggleEye) forControlEvents:UIControlEventTouchUpInside];
        [self.contentView addSubview:_eyeBtn];

        [NSLayoutConstraint activateConstraints:@[
            [_titleLabel.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
            [_titleLabel.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [_titleLabel.widthAnchor constraintEqualToConstant:92],
            [_eyeBtn.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-12],
            [_eyeBtn.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [_eyeBtn.widthAnchor constraintEqualToConstant:44],
            [_field.leadingAnchor constraintEqualToAnchor:_titleLabel.trailingAnchor constant:10],
            [_field.trailingAnchor constraintEqualToAnchor:_eyeBtn.leadingAnchor constant:-6],
            [_field.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:10],
            [_field.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-10],
        ]];
    }
    return self;
}

- (void)aweca_toggleEye {
    BOOL secure = !self.field.secureTextEntry;
    self.field.secureTextEntry = secure;
    [self.eyeBtn setTitle:(secure ? @"显示" : @"隐藏") forState:UIControlStateNormal];
    if (self.onEyeToggle) self.onEyeToggle(self);
}

@end

#pragma mark - 设置页

// v0.4.4：系统 footer 在陌陌的 tableView 里会被压成单行、右侧截断，
// 统一改成多行自定义视图（numberOfLines = 0 + 自动高度）
// v0.4.9.6：与主页一致，分组标题 / footer / 单元格文字统一到同一条左基线
// v0.4.9.7：同主页 —— 只读已存在的 cell，不再走 rectForRowAtIndexPath（会和 footer 高度互相递归）
static CGFloat AWECAMeasureLeading(UITableView *tv) {
    // v0.4.9.9：本页大部分行是自定义字段 cell（标题在 titleLabel 里，textLabel 是空的），
    // 先认它；否则会全部落空、退回估算值，标题又跟输入框错开。
    for (UITableViewCell *c in tv.visibleCells) {
        if (![c isKindOfClass:[AWECAAPIFieldCell class]]) continue;
        UILabel *lab = ((AWECAAPIFieldCell *)c).titleLabel;
        if (!lab || lab.hidden || !lab.text.length) continue;
        CGFloat x = CGRectGetMinX(c.frame) + CGRectGetMinX([lab convertRect:lab.bounds toView:c]);
        if (x > 0) return x;
    }
    for (UITableViewCell *c in tv.visibleCells) {
        UILabel *lab = c.textLabel;
        if (!lab || lab.hidden || !lab.text.length) continue;
        if (c.imageView.image) continue;     // 带图标的行文字被推右，不能当基准
        CGFloat x = CGRectGetMinX(c.frame) + CGRectGetMinX(lab.frame);
        if (x > 0) return x;
    }
    return 36;   // 卡片左缘 20 + 内边距 16
}

static UIView *AWECAMakeFooter(NSString *text, CGFloat x, CGFloat width) {
    return SLAlignFooter(text, x, width);
}

// v0.4.9.2：系统分区头会把英文强制全大写（Fish Audio → FISH AUDIO），改成自定义视图。
// v0.4.9.9：左基线改由 SLAlignBox 自校正，不再假设盒子摆在表格最左边。
static UIView *AWECAMakeHeader(NSString *text, CGFloat x, CGFloat width) {
    return SLAlignHeader(text, x, width);
}

@interface AWECAAPISettingsController () <UIDocumentPickerDelegate>
@end

@implementation AWECAAPISettingsController {

    AWECATTSManager *_mgr;
    BOOL _advancedExpanded;   // v0.4.5：TOS 与识别资源 ID 合并成一组，共用这个折叠开关
    CGFloat _awecaLeading;    // v0.4.9.6：统一左基线（单元格文字左边缘）
    BOOL _fishModelExpanded;  // v0.1.25：模型选项是否原地展开
    BOOL _fishModelAnimating; // v0.1.26：展开动画期间给新行加位移
    BOOL _fishModelBusy;      // v0.1.26：动画期间忽略连点
}

// v0.4.6：跟主面板一致，改用 insetGrouped 圆角卡片样式
- (instancetype)init {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    _mgr = [AWECATTSManager shared];
    self.title = @"API 凭证";
    // v0.4.50：跟设置页统一 —— 透明表格 + 超薄毛玻璃底，标题与「完成」都走胶囊
    self.navigationItem.titleView = SLPillTitleView(@"API 凭证");
    SLInstallPillBack(self);   // v0.4.53：返回键也走胶囊，跟标题 / 完成一套
    SLApplyGlassTable(self.tableView);
    self.tableView.separatorInset = UIEdgeInsetsMake(0, 16, 0, 0);
    self.tableView.estimatedSectionFooterHeight = 28;
    self.tableView.estimatedSectionHeaderHeight = 26;
    [self.tableView registerClass:[AWECAAPIFieldCell class] forCellReuseIdentifier:@"field"];
    self.navigationItem.rightBarButtonItem = SLPillBarItem(@"完成", self, @selector(aweca_saveAll));
    _advancedExpanded = NO;
}

- (CGFloat)aweca_leading:(UITableView *)tv {
    if (_awecaLeading <= 0) _awecaLeading = AWECAMeasureLeading(tv);
    return _awecaLeading;
}

// v0.4.9.7：删掉布局回调里的 reloadData（布局中重建表格会反复触发自身布局）

#pragma mark - 字段读写

static NSString *AWECATrimStr(NSString *s) {
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
}

// 行模型：tag 标识字段；扩展区的行 index 从固定行之后线性排布
- (void)aweca_applyField:(NSInteger)fieldIndex text:(NSString *)text {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSString *v = AWECATrimStr(text);
    switch (fieldIndex) {
        case 0: _mgr.appID = v; break;
        case 1: _mgr.accessToken = v; break;
        case 2: _mgr.fishAPIKey = v; break;
        case 3: [ud setObject:v forKey:kAWECATOSAccessKey]; break;
        case 4: [ud setObject:v forKey:kAWECATOSSecretKey]; break;
        case 5: [ud setObject:v forKey:kAWECATOSBucket]; break;
        case 6: [ud setObject:v forKey:kAWECATOSRegion]; break;
        case 7: [ud setObject:v forKey:kAWECAASRResourceId]; break;
        default: break;
    }
}

- (NSString *)aweca_valueForField:(NSInteger)fieldIndex {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    switch (fieldIndex) {
        case 0: return _mgr.appID ?: @"";
        case 1: return _mgr.accessToken ?: @"";
        case 2: return _mgr.fishAPIKey ?: @"";
        case 3: return [ud stringForKey:kAWECATOSAccessKey] ?: @"";
        case 4: return [ud stringForKey:kAWECATOSSecretKey] ?: @"";
        case 5: return [ud stringForKey:kAWECATOSBucket] ?: @"";
        case 6: return [ud stringForKey:kAWECATOSRegion] ?: @"";
        case 7: return [ud stringForKey:kAWECAASRResourceId] ?: @"";
        default: return @"";
    }
}

// 扩展区的第 idx 个字段 -> 全局字段编号（无则 -1）
- (NSInteger)aweca_fieldIndexInExtraRow:(NSInteger)row {
    if (!_advancedExpanded) return -1;
    if (row < 1) return -1;                 // 第 0 行是折叠行本身
    if (row <= 4) return 3 + (row - 1);     // 1..4 → AK / SK / Bucket / Region
    if (row == 5) return 7;                 // 5 → 识别资源 ID
    return -1;
}

- (NSString *)aweca_placeholderForField:(NSInteger)f {
    switch (f) {
        case 0: return @"数字 ID";
        case 1: return @"以 AKLT 开头的 Key";
        case 2: return @"Fish Audio 的 Key";
        case 3: return @"AccessKey ID";
        case 4: return @"SecretAccessKey";
        case 5: return @"私有桶名称";
        case 6: return @"留空 = cn-beijing";
        case 7: return @"留空 = volc.seedasr.auc";
        default: return @"";
    }
}

- (NSString *)aweca_titleForField:(NSInteger)f {
    switch (f) {
        case 0: return @"App ID";
        case 1: return @"API Key";
        case 2: return @"API Key";
        case 3: return @"AK ID";
        case 4: return @"SK";
        case 5: return @"Bucket";
        case 6: return @"区域";
        case 7: return @"资源 ID";
        default: return @"";
    }
}

- (BOOL)aweca_isSecureField:(NSInteger)f {
    return (f == 1) || (f == 2) || (f == 4);
}

#pragma mark - 保存

- (void)aweca_saveAll {
    [self.view endEditing:YES];
    // 从所有可见 cell 收集当前值（不可见折叠区的值在编辑结束回调里已即时落库，不会丢）
    for (AWECAAPIFieldCell *cell in [self.tableView visibleCells]) {
        if (![cell isKindOfClass:[AWECAAPIFieldCell class]]) continue;
        [self aweca_applyField:cell.eyeBtn.tag text:cell.field.text];
    }
    [_mgr saveConfig];
    [[NSUserDefaults standardUserDefaults] synchronize];
    if ([AWECATOSUploader hasCredentials]) {
        [AWECAUtils showToast:@"已保存" duration:1.5];
    } else {
        [AWECAUtils showToast:@"已保存（TOS 配置不完整时，语音转音色不可用）" duration:2.0];
    }
}

#pragma mark - 表格数据

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    return 4;   // 火山 / Fish / 语音转音色（高级）/ 备份
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    if (section == 0) return 2;                       // 火山：App ID + API Key
    if (section == 1) {                               // Fish：API Key + 模型（展开时多 4 行选项）
        return 2 + (_fishModelExpanded ? 4 : 0);
    }
    if (section == 3) return 2;                       // 备份：导出 / 还原
    return 1 + (_advancedExpanded ? 5 : 0);   // 高级：1 个折叠行 + 5 个字段（TOS 4 个 + 识别资源 ID）
}

// v0.4.9.2：三处叫法统一为「语音转音色」，与本页可见功能名一致
- (NSString *)aweca_headerForSection:(NSInteger)section {
    if (section == 0) return @"火山引擎（豆包音色）";
    if (section == 1) return @"Fish Audio";
    if (section == 3) return @"备份";
    return @"语音转音色";
}

- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section {
    return AWECAMakeHeader([self aweca_headerForSection:section], [self aweca_leading:tableView], tableView.bounds.size.width);
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    (void)tableView;
    return section == 0 ? 26 : 22;
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 1 && indexPath.row >= 2) return 56.0;
    return UITableViewAutomaticDimension;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    (void)tableView;
    (void)section;
    return nil;   // 全部改走 viewForFooterInSection（多行，不截断）
}

- (NSString *)aweca_footerForSection:(NSInteger)section {
    if (section == 0) return @"控制台 → API Key 管理获取，仅存本机";
    if (section == 1) return @"Key 在 Fish Audio 官网 → 左侧「开发者」 → 创建 API 密钥\n模型决定音质与价格，免费档只能用 s2.1-pro-free；s1 的情绪标签是圆括号";
    if (section == 3) return @"备份含全部设置：凭证、音色、模型、情绪、语速音量音调、口令、语音装填、悬浮球、主页伪装\n不含音色库与语音包文件；还原按同名键覆盖，文件里没有的项保持本机值";
    // v0.4.9.1：原句用「；」串了三件事，一行读不下来；按分号拆行，句末不再加句号
    return @"对象存储（TOS）用于「语音转音色」功能的音频存储\n音频上传至存储桶后，再执行音色替换处理\n识别资源 ID 留空即标准版，一般不需要修改";
}

- (UIView *)tableView:(UITableView *)tableView viewForFooterInSection:(NSInteger)section {
    return AWECAMakeFooter([self aweca_footerForSection:section], [self aweca_leading:tableView], tableView.bounds.size.width);
}

// 按文本实算高度，保证多行说明完整显示（系统默认单行会截断）
- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    NSString *text = [self aweca_footerForSection:section];
    if (!text.length) return 0;
    CGFloat w = tableView.bounds.size.width - 68;   // 左基线 36 + 右 16 + 余量，不在此处调测量（会递归）
    if (w <= 0) return UITableViewAutomaticDimension;
    CGRect r = [text boundingRectWithSize:CGSizeMake(w, CGFLOAT_MAX)
                                  options:NSStringDrawingUsesLineFragmentOrigin
                               attributes:@{NSFontAttributeName: [UIFont systemFontOfSize:12]}
                                  context:nil];
    return ceil(r.size.height) + 14;
}

// v0.4.50：单元格底色统一在 willDisplay 里刷，不用逐分支去改 ——
// 本页 cell 有 field / backup / fold 三种来源，逐个设色迟早漏一个。
- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    cell.backgroundColor = SLGlassCellColor();
    // v0.1.26：模型卡插入时从上方 10pt 落位，跟箭头旋转同步，不再是「啪」一下整段换页
    if (_fishModelAnimating && indexPath.section == 1 && indexPath.row >= 2 &&
        [cell isKindOfClass:[SLFishModelOptionCell class]]) {
        UIView *card = ((SLFishModelOptionCell *)cell).card;
        card.transform = CGAffineTransformMakeTranslation(0, -10);
        [UIView animateWithDuration:0.34 delay:0 usingSpringWithDamping:0.9 initialSpringVelocity:0.4
                            options:UIViewAnimationOptionCurveEaseOut animations:^{
            card.transform = CGAffineTransformIdentity;
        } completion:nil];
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    // v0.4.9.9：备份分组 —— 导出到文件 / 从文件还原
    if (indexPath.section == 3) {
        static NSString *backupId = @"backup";
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:backupId];
        if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:backupId];
        cell.textLabel.font = [UIFont systemFontOfSize:15];
        cell.textLabel.textColor = [UIColor labelColor];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.detailTextLabel.font = [UIFont systemFontOfSize:13];
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
        if (indexPath.row == 0) {
            cell.textLabel.text = @"导出备份";
            cell.detailTextLabel.text = @"全部设置";
        } else {
            cell.textLabel.text = @"从文件还原";
            cell.detailTextLabel.text = @"选 .json";
        }
        return cell;
    }

    // v0.1.25：Fish 组 —— 0 行 Key，1 行模型标题，展开时 2..5 行是四个模型选项
    if (indexPath.section == 1 && indexPath.row >= 2) {
        static NSString *optId = @"fishmodelopt";
        SLFishModelOptionCell *cell = [tableView dequeueReusableCellWithIdentifier:optId];
        if (!cell) cell = [[SLFishModelOptionCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:optId];
        NSArray *rows = [self aweca_fishModelRows];
        NSArray *row = rows[indexPath.row - 2];
        cell.name.text = row[0];
        cell.note.text = row[1];
        NSString *cur = _mgr.fishModel.length ? _mgr.fishModel : @"s2.1-pro-free";
        cell.tick.hidden = ![cur isEqualToString:row[0]];
        cell.separatorInset = UIEdgeInsetsMake(0, tableView.bounds.size.width, 0, 0);
        return cell;
    }

    if (indexPath.section == 1 && indexPath.row == 1) {
        static NSString *modelId = @"fishmodel";
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:modelId];
        if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:modelId];
        cell.textLabel.text = @"模型";
        cell.textLabel.font = [UIFont systemFontOfSize:15];
        cell.textLabel.textColor = [UIColor labelColor];
        cell.detailTextLabel.font = [UIFont systemFontOfSize:15];
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
        cell.detailTextLabel.text = _mgr.fishModel.length ? _mgr.fishModel : @"s2.1-pro-free";
        cell.accessoryView = [self aweca_chevronExpanded:_fishModelExpanded];
        cell.accessoryType = UITableViewCellAccessoryNone;
        return cell;
    }

    // 高级区的折叠入口行（TOS 上传 + 识别资源 ID 合成一组，一次展开）
    if (indexPath.section == 2 && indexPath.row == 0) {
        static NSString *foldId = @"fold";
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:foldId];
        if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:foldId];
        BOOL expanded = _advancedExpanded;
        // 标题只留主干，箭头交给右侧系统 chevron（不再把「›」写进文字里）
        cell.textLabel.text = @"TOS 设置";
        cell.textLabel.font = [UIFont systemFontOfSize:14];
        cell.textLabel.textColor = [UIColor labelColor];
        cell.accessoryView = nil;
        cell.accessoryType = UITableViewCellAccessoryNone;
        UIView *chev = [self aweca_chevronExpanded:expanded];
        if (chev) {
            cell.accessoryView = chev;
        } else if (!expanded) {
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        }
        return cell;
    }

    NSInteger f = -1;
    if (indexPath.section == 0) f = indexPath.row;                 // 0/1
    else if (indexPath.section == 1) f = 2;                        // Fish Key（只有第 0 行走这里）
    else f = [self aweca_fieldIndexInExtraRow:indexPath.row];

    AWECAAPIFieldCell *cell = [tableView dequeueReusableCellWithIdentifier:@"field" forIndexPath:indexPath];
    cell.titleLabel.text = [self aweca_titleForField:f];
    cell.field.placeholder = [self aweca_placeholderForField:f];
    cell.field.text = [self aweca_valueForField:f];
    cell.field.secureTextEntry = [self aweca_isSecureField:f];
    cell.eyeBtn.hidden = ![self aweca_isSecureField:f];
    cell.eyeBtn.tag = f;                    // 字段编号随 cell 走，保存时按编号落库
    cell.field.tag = f;
    // 注意：不能 removeTarget（会清掉 cell 内部的明文切换 handler）；
    // UIControl 对相同 target/action 自动去重，重复 addTarget 安全
    [cell.eyeBtn addTarget:self action:@selector(aweca_eyeTapped:) forControlEvents:UIControlEventTouchUpInside];
    [cell.field addTarget:self action:@selector(aweca_fieldEdited:) forControlEvents:UIControlEventEditingDidEnd];
    return cell;
}

- (void)aweca_eyeTapped:(UIButton *)sender {
    (void)sender;   // cell 内部已切换明文；此处仅保留目标-动作链路
}

// 折叠指示箭头（展开朝下，收起朝右）；取不到系统图标时返回 nil 由调用方降级
- (UIView *)aweca_chevronExpanded:(BOOL)expanded {
    UIImage *img = [UIImage systemImageNamed:(expanded ? @"chevron.down" : @"chevron.right")];
    if (!img) return nil;
    UIImageView *iv = [[UIImageView alloc] initWithImage:img];
    iv.frame = CGRectMake(0, 0, 13, 13);
    iv.contentMode = UIViewContentModeScaleAspectFit;
    iv.tintColor = [UIColor tertiaryLabelColor];
    return iv;
}

- (void)aweca_fieldEdited:(UITextField *)field {
    [self aweca_applyField:field.tag text:field.text];
    [_mgr saveConfig];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 3) {
        if (indexPath.row == 0) [self aweca_exportBackup];
        else [self aweca_pickBackup];
        return;
    }
    if (indexPath.section == 1) {
        if (indexPath.row == 1) {
            [self aweca_setFishModelExpanded:!_fishModelExpanded];
            return;
        }
        if (indexPath.row >= 2) {
            NSArray *rows = [self aweca_fishModelRows];
            NSString *model = rows[indexPath.row - 2][0];
            [self aweca_setFishModelExpanded:NO];
            [self aweca_setFishModel:model];
            return;
        }
        return;   // 第 0 行是输入框，不处理
    }
    if (indexPath.section == 2 && indexPath.row == 0) {
        [self aweca_setAdvancedExpanded:!_advancedExpanded];
    }
}

#pragma mark - 原地展开动画（v0.1.26）

// 箭头从「右」转到「下」，转完再换图，避免两张图硬切
- (void)aweca_rotateChevronInCell:(UITableViewCell *)cell expanded:(BOOL)expanded {
    UIView *acc = cell.accessoryView;
    if (!acc) { cell.accessoryView = [self aweca_chevronExpanded:expanded]; return; }
    [UIView animateWithDuration:0.22 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
        acc.transform = expanded ? CGAffineTransformMakeRotation(M_PI_2) : CGAffineTransformIdentity;
    } completion:^(BOOL finished) {
        cell.accessoryView = [self aweca_chevronExpanded:expanded];
    }];
}

- (void)aweca_setFishModelExpanded:(BOOL)expand {
    if (_fishModelExpanded == expand || _fishModelBusy) return;
    _fishModelBusy = YES;

    UITableView *tv = self.tableView;
    UITableViewCell *head = [tv cellForRowAtIndexPath:[NSIndexPath indexPathForRow:1 inSection:1]];
    if (head) [self aweca_rotateChevronInCell:head expanded:expand];

    NSMutableArray *paths = [NSMutableArray array];
    for (NSInteger r = 2; r <= 5; r++) [paths addObject:[NSIndexPath indexPathForRow:r inSection:1]];

    if (expand) {
        // 行数先变，再插入：顺序反了 numberOfRows 和实际行数会对不上
        _fishModelExpanded = YES;
        _fishModelAnimating = YES;
        [tv beginUpdates];
        [tv insertRowsAtIndexPaths:paths withRowAnimation:UITableViewRowAnimationFade];
        [tv endUpdates];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            self->_fishModelAnimating = NO;
            self->_fishModelBusy = NO;
        });
    } else {
        _fishModelAnimating = NO;
        // 先让卡片轻轻缩一下，0.15s 后再删行；删行那一刻才切行数，避免表格数据源错位
        for (NSIndexPath *ip in tv.indexPathsForVisibleRows) {
            if (ip.section != 1 || ip.row < 2) continue;
            UITableViewCell *c = [tv cellForRowAtIndexPath:ip];
            if (![c isKindOfClass:[SLFishModelOptionCell class]]) continue;
            UIView *card = ((SLFishModelOptionCell *)c).card;
            [UIView animateWithDuration:0.14 delay:0 options:UIViewAnimationOptionCurveEaseIn animations:^{
                card.transform = CGAffineTransformMakeScale(0.96, 0.96);
                card.alpha = 0.0;
            } completion:nil];
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            self->_fishModelExpanded = NO;
            [tv beginUpdates];
            [tv deleteRowsAtIndexPaths:paths withRowAnimation:UITableViewRowAnimationFade];
            [tv endUpdates];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ self->_fishModelBusy = NO; });
        });
    }
}

- (void)aweca_setAdvancedExpanded:(BOOL)expand {
    if (_advancedExpanded == expand) return;
    _advancedExpanded = expand;

    UITableView *tv = self.tableView;
    UITableViewCell *head = [tv cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:2]];
    if (head) [self aweca_rotateChevronInCell:head expanded:expand];

    NSMutableArray *paths = [NSMutableArray array];
    for (NSInteger r = 1; r <= 5; r++) [paths addObject:[NSIndexPath indexPathForRow:r inSection:2]];
    [tv beginUpdates];
    if (expand) [tv insertRowsAtIndexPaths:paths withRowAnimation:UITableViewRowAnimationFade];
    else [tv deleteRowsAtIndexPaths:paths withRowAnimation:UITableViewRowAnimationFade];
    [tv endUpdates];
}

#pragma mark - Fish 模型（v0.1.23）

- (NSArray<NSArray<NSString *> *> *)aweca_fishModelRows {
    return @[
        @[@"s2.1-pro-free", @"免费档 · 不花钱，日常够用"],
        @[@"s2.1-pro",      @"付费档 · 音质更好"],
        @[@"s2-pro",        @"旗舰档 · 音质最好，按量计费"],
        @[@"s1",            @"旧版 · 情绪标签用圆括号"],
    ];
}

// [开心] -> (开心)：只换最外层那一对括号，中间内容不动
static NSString *SLAwecaConvertEmotionTag(NSString *s, BOOL toParen) {
    if (![s isKindOfClass:[NSString class]] || s.length < 2) return s;
    unichar first = [s characterAtIndex:0];
    unichar last = [s characterAtIndex:s.length - 1];
    if (toParen && first == '[' && last == ']') {
        return [NSString stringWithFormat:@"(%@)", [s substringWithRange:NSMakeRange(1, s.length - 2)]];
    }
    if (!toParen && first == '(' && last == ')') {
        return [NSString stringWithFormat:@"[%@]", [s substringWithRange:NSMakeRange(1, s.length - 2)]];
    }
    return s;
}

- (void)aweca_convertEmotionTagsToParen:(BOOL)toParen {
    NSMutableArray *all = [_mgr.fishEmotionAll mutableCopy];
    if (!all.count) return;
    NSUInteger changed = 0;
    for (NSUInteger i = 0; i < all.count; i++) {
        NSString *old = all[i];
        NSString *neo = SLAwecaConvertEmotionTag(old, toParen);
        if (![neo isEqualToString:old]) { all[i] = neo; changed++; }
    }
    if (changed) {
        _mgr.fishEmotionAll = all;
        [_mgr saveConfig];
    }
    SLLog(@"FISH 情绪标签转换 -> %@，改了 %lu 条", toParen ? @"圆括号" : @"方括号", (unsigned long)changed);
}

- (void)aweca_setFishModel:(NSString *)m {
    NSString *old = _mgr.fishModel.length ? _mgr.fishModel : @"s2.1-pro-free";
    if ([m isEqualToString:old]) return;

    if ([m isEqualToString:@"s1"]) {
        NSString *msg = @"s1 的情绪标签要用圆括号，当前标签是方括号。\n要不要把现有标签一起转过去？";
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"切换到 s1 模型"
                                                                  message:msg
                                                           preferredStyle:UIAlertControllerStyleAlert];
        __weak typeof(self) weakSelf = self;
        [a addAction:[UIAlertAction actionWithTitle:@"自动转换" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
            __strong typeof(weakSelf) self2 = weakSelf;
            [self2 aweca_convertEmotionTagsToParen:YES];
            [self2 aweca_applyFishModel:m];
        }]];
        [a addAction:[UIAlertAction actionWithTitle:@"保持原样" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
            __strong typeof(weakSelf) self2 = weakSelf;
            [self2 aweca_applyFishModel:m];
        }]];
        [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:a animated:YES completion:nil];
        return;
    }

    // 从 s1 切回 s2.x：顺手把圆括号换回方括号（不改也能用，但统一更省心）
    if ([old isEqualToString:@"s1"]) [self aweca_convertEmotionTagsToParen:NO];
    [self aweca_applyFishModel:m];
}

- (void)aweca_applyFishModel:(NSString *)m {
    _mgr.fishModel = m ?: @"s2.1-pro-free";
    [_mgr saveConfig];
    [[NSUserDefaults standardUserDefaults] synchronize];
    NSMutableArray *reloads = [NSMutableArray arrayWithObject:[NSIndexPath indexPathForRow:1 inSection:1]];
    if (_fishModelExpanded) {
        for (NSInteger r = 2; r <= 5; r++) [reloads addObject:[NSIndexPath indexPathForRow:r inSection:1]];
    }
    [self.tableView reloadRowsAtIndexPaths:reloads withRowAnimation:UITableViewRowAnimationNone];
    [AWECAUtils showToast:[NSString stringWithFormat:@"模型：%@", _mgr.fishModel] duration:1.6];
    SLLog(@"FISH 模型切换 -> %@", _mgr.fishModel);
}

#pragma mark - 备份 / 还原

- (void)aweca_exportBackup {
    NSString *err = nil;
    NSString *path = [SLAPIBackup exportToFileError:&err];
    if (!path.length) {
        [AWECAUtils showToast:[NSString stringWithFormat:@"导出失败：%@", err ?: @"未知原因"] duration:2.4];
        return;
    }

    NSURL *url = [NSURL fileURLWithPath:path];
    UIActivityViewController *ac = [[UIActivityViewController alloc] initWithActivityItems:@[url]
                                                                   applicationActivities:nil];
    if (ac.popoverPresentationController) {
        ac.popoverPresentationController.sourceView = self.view;
        ac.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(self.view.bounds),
                                                                 CGRectGetMidY(self.view.bounds), 1, 1);
    }
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)aweca_pickBackup {
    UIDocumentPickerViewController *p =
        [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeJSON] asCopy:YES];
    p.delegate = self;
    p.allowsMultipleSelection = NO;
    [self presentViewController:p animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    (void)controller;
    NSURL *url = urls.firstObject;
    if (!url) return;

    NSString *err = nil;
    NSDictionary *snap = [SLAPIBackup readFileAtURL:url error:&err];
    if (!snap) {
        [AWECAUtils showToast:[NSString stringWithFormat:@"还原失败：%@", err ?: @"文件无法识别"] duration:2.4];
        return;
    }

    NSString *msg = [NSString stringWithFormat:@"%@\n同名的设置项会被覆盖，文件里没有的项保持本机值", [SLAPIBackup summaryOfSnapshot:snap]];
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"还原全部设置"
                                                               message:msg
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"还原" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        NSString *applyErr = nil;
        BOOL ok = [SLAPIBackup applySnapshot:snap error:&applyErr];
        [weakSelf.tableView reloadData];
        [AWECAUtils showToast:ok ? @"设置已还原"
                                : [NSString stringWithFormat:@"还原失败：%@", applyErr ?: @"未知原因"]
                             duration:2.0];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

@end
