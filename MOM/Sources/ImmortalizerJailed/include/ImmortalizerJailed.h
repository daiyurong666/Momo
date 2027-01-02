#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 启动内建的真后台保活模块。需在主程序启动早期（didFinishLaunching 顶部）调用一次。
FOUNDATION_EXPORT void IMStart(void);

/// 从当前最顶层控制器弹出真后台控制面板（等同长按悬浮球）。
FOUNDATION_EXPORT void IMPresentControlSheet(void);

NS_ASSUME_NONNULL_END
