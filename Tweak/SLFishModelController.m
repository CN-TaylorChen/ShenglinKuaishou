//
//  SLFishModelController.m
//  声临 · 快手版 —— Fish Audio 模型选择（v0.1.24）
//
//  观感跟「音色列表」「设置页」一套：玻璃表底 + 玻璃片单元格 + 胶囊标题 / 返回 +
//  名字与说明左对齐两行 + 右侧勾。原来用系统 ActionSheet，跟整套毛玻璃页割裂。
//

#import "SLFishModelController.h"
#import "SLGlass.h"
#import "SLLog.h"

static NSString *const kSLFishModelCellId = @"slfishmodel";

// 一行：模型名 + 一句话说明
static NSArray<NSArray<NSString *> *> *SLFishModelRows(void) {
    return @[
        @[@"s2.1-pro-free", @"免费档 · 不花钱，日常够用"],
        @[@"s2.1-pro",      @"付费档 · 音质更好"],
        @[@"s2-pro",        @"旗舰档 · 音质最好，按量计费"],
        @[@"s1",            @"旧版 · 情绪标签用圆括号"],
    ];
}

@interface SLFishModelRowCell : UITableViewCell
@property (nonatomic, strong) UILabel *name;
@property (nonatomic, strong) UILabel *note;
@property (nonatomic, strong) UIImageView *tick;
@end

@implementation SLFishModelRowCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleDefault;

        _name = [[UILabel alloc] initWithFrame:CGRectZero];
        _name.font = [UIFont systemFontOfSize:15];
        _name.textColor = [UIColor labelColor];
        [self.contentView addSubview:_name];

        _note = [[UILabel alloc] initWithFrame:CGRectZero];
        _note.font = [UIFont systemFontOfSize:11];
        _note.textColor = [UIColor tertiaryLabelColor];
        [self.contentView addSubview:_note];

        UIImage *tickImg = [UIImage systemImageNamed:@"checkmark"];
        _tick = [[UIImageView alloc] initWithImage:tickImg];
        _tick.tintColor = [UIColor systemBlueColor];
        _tick.contentMode = UIViewContentModeCenter;
        _tick.hidden = YES;
        [self.contentView addSubview:_tick];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.contentView.bounds.size.width;
    CGFloat x = 16.0;
    _name.frame = CGRectMake(x, 10, w - x - 48, 21);
    _note.frame = CGRectMake(x, 31, w - x - 48, 16);
    _tick.frame = CGRectMake(w - 34, (self.contentView.bounds.size.height - 22) / 2.0, 22, 22);
}

@end

@interface SLFishModelController ()
@property (nonatomic, strong) NSArray<NSArray<NSString *> *> *rows;
@end

@implementation SLFishModelController

- (instancetype)init {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    _rows = SLFishModelRows();
    self.title = @"Fish 模型";
    self.navigationItem.titleView = SLPillTitleView(@"Fish 模型");
    SLInstallPillBack(self);
    SLApplyGlassTable(self.tableView);
    self.tableView.separatorInset = UIEdgeInsetsMake(0, 16, 0, 0);
    self.tableView.rowHeight = 58.0;
    [self.tableView registerClass:[SLFishModelRowCell class] forCellReuseIdentifier:kSLFishModelCellId];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return (NSInteger)_rows.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return nil;
}

- (UIView *)tableView:(UITableView *)tableView viewForFooterInSection:(NSInteger)section {
    (void)section;
    UIView *wrap = [[UIView alloc] initWithFrame:CGRectMake(0, 0, tableView.bounds.size.width, 52)];
    UILabel *lab = [[UILabel alloc] initWithFrame:CGRectMake(20, 8, tableView.bounds.size.width - 40, 36)];
    lab.text = @"模型决定音质与价格。免费档只能用 s2.1-pro-free；s1 的情绪标签是圆括号 (tag)。";
    lab.font = [UIFont systemFontOfSize:12];
    lab.textColor = [UIColor secondaryLabelColor];
    lab.numberOfLines = 0;
    [wrap addSubview:lab];
    return wrap;
}

- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return 52.0;
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return 8.0;
}

- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView; (void)indexPath;
    cell.backgroundColor = SLGlassCellColor();
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    SLFishModelRowCell *cell = [tableView dequeueReusableCellWithIdentifier:kSLFishModelCellId forIndexPath:indexPath];
    NSArray *row = _rows[indexPath.row];
    cell.name.text = row[0];
    cell.note.text = row[1];
    NSString *cur = _currentModel.length ? _currentModel : @"s2.1-pro-free";
    cell.tick.hidden = ![cur isEqualToString:row[0]];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSString *model = _rows[indexPath.row][0];
    SLLog(@"FISH 模型列表选中 %@", model);
    if (self.onModelSelected) self.onModelSelected(model);
    [self.navigationController popViewControllerAnimated:YES];
}

@end
