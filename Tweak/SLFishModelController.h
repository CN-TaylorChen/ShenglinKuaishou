//
//  SLFishModelController.h
//  声临 · 快手版 —— Fish Audio 模型选择（v0.1.24）
//
//  原来是系统 ActionSheet，跟本工程整套毛玻璃页割裂。改成跟「音色列表」同一套：
//  超薄毛玻璃表底 + 玻璃片单元格 + 胶囊标题 + 胶囊返回键，选中项右侧打勾。
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface SLFishModelController : UITableViewController

/// 当前模型（进来时打勾）
@property (nonatomic, copy, nullable) NSString *currentModel;
/// 选中回调（点哪一行回哪一行的模型名）
@property (nonatomic, copy, nullable) void (^onModelSelected)(NSString *model);

@end

NS_ASSUME_NONNULL_END
