//
//  IMIntegrator.m
//  MOM 内建真后台（基于 GPLv3 开源项目 ImmortalizerJailed）
//
//  与上游 dylib 的 constructor 不同：本工程把保活能力静态编入主程序，
//  由 Swift 侧在 didFinishLaunching 顶部调用 IMStart()，不产生新的动态库，
//  也不会触发主程序自身的防注入校验。
//

#import "IMIntegrator.h"
#import "IMState.h"
#import "IMSceneHooks.h"
#import "IMLifecycleHooks.h"
#import "IMPauseShield.h"
#import "IMNotificationHooks.h"
#import "IMKeepAlive.h"
#import "IMOrbWindow.h"
#import "IMLog.h"
#import "Compat.h"
#import "IMStrings.h"

#import <dlfcn.h>
#import <notify.h>

static void IMClientPrefsChanged(CFNotificationCenterRef center,
                                 void *observer,
                                 CFStringRef name,
                                 const void *object,
                                 CFDictionaryRef userInfo) {
    dispatch_async(dispatch_get_main_queue(), ^{
        IMLog(@"prefs changed");
        [[IMState shared] reloadPrefs];
        [[IMKeepAlive shared] reevaluate];
        [[IMOrbWindow shared] refresh];
    });
}

void IMStart(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        @autoreleasepool {
            IMLog(@"Immortalizer %@ starting in MOM (%@)", IMVersionString, IMOSVersionString());

            // 确保要 hook 的系统框架已经加载；dlopen 幂等。
            dlopen("/System/Library/Frameworks/AVFoundation.framework/AVFoundation", RTLD_NOW);
            dlopen("/System/Library/Frameworks/UserNotifications.framework/UserNotifications", RTLD_NOW);
            dlopen("/System/Library/Frameworks/CoreLocation.framework/CoreLocation", RTLD_NOW);

            [IMState shared];
            [IMSceneHooks install];
            [IMLifecycleHooks install];
            [IMPauseShield install];
            [IMNotificationHooks install];
            [IMKeepAlive shared];

            CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                            NULL,
                                            IMClientPrefsChanged,
                                            CFSTR("com.sergy.immortalizerjailed.updateprefs"),
                                            NULL,
                                            CFNotificationSuspensionBehaviorDeliverImmediately);

            NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
            __weak NSNotificationCenter *weakCenter = center;
            [center addObserverForName:UIApplicationDidBecomeActiveNotification
                                object:nil
                                 queue:NSOperationQueue.mainQueue
                            usingBlock:^(NSNotification *note) {
                [weakCenter postNotificationName:IMLanguageDidChangeNotification object:nil];
            }];

            dispatch_async(dispatch_get_main_queue(), ^{
                [[IMOrbWindow shared] showOrb];
                [[IMKeepAlive shared] reevaluate];

                IMState *state = [IMState shared];
                if (state.enabled && state.physicalBackground) {
                    [[IMKeepAlive shared] handleBackground];
                }
            });
        }
    });
}

void IMPresentControlSheet(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [[IMOrbWindow shared] presentControlSheet];
    });
}
