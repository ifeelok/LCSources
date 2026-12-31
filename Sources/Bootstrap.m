// LCSources entry point: registers a redesigned "Sources" tab
// through LiveContainer's LCUITweakHelper Add-on channel.
// Only activates from Documents/Tweaks/UIAddOns in the LC host.
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#include <dlfcn.h>
#import <objc/runtime.h>

extern UIViewController *LCSourcesTabViewController(void);

@interface LCUITweakHelper : NSObject
+ (void)registerTabBarItem:(UIViewController * (^)(void))vcBuilder
                       tag:(NSString *)tag
                tabBarText:(NSString *)tabBarText
         tabBarSystemImage:(NSString *)tabBarSystemImage;
@end

static BOOL LCSourcesIsPrimaryLiveContainer(void) {
    NSArray *urlTypes = NSBundle.mainBundle.infoDictionary[@"CFBundleURLTypes"];
    for (NSDictionary *urlType in urlTypes) {
        for (NSString *scheme in urlType[@"CFBundleURLSchemes"]) {
            if ([scheme isEqualToString:@"livecontainer"]) return YES;
        }
    }
    return NO;
}

static void LCSourcesStartOverlay(void);

__attribute__((constructor))
static void LCSourcesConstructor(void) {
    Dl_info info;
    if (!dladdr((const void *)&LCSourcesConstructor, &info) || !info.dli_fname) return;
    NSString *parent = [@(info.dli_fname).stringByDeletingLastPathComponent lastPathComponent];
    if (![parent isEqualToString:@"UIAddOns"] &&
        ![parent isEqualToString:@"global"]) return;
    Class helper = NSClassFromString(@"LCUITweakHelper");
    if (!helper || !LCSourcesIsPrimaryLiveContainer()) return;
    (void)helper;
    LCSourcesStartOverlay();
}

// MARK: - Overlay the stock Sources page
//
// No extra tab: when the stock Sources tab is selected, our
// SourcesView is added as a child covering it. Switching tabs
// removes the overlay, so the stock page stays reachable by
// disabling the plugin.

static UIViewController *LCSourcesOverlayVC = nil;

static BOOL LCSourcesIsStockSources(UIViewController *vc,
                                    UITabBarController *tab,
                                    NSUInteger index) {
    NSString *title = vc.tabBarItem.title ?: @"";
    if (title.length == 0 && index < tab.tabBar.items.count) {
        title = ((UITabBarItem *)tab.tabBar.items[index]).title ?: @"";
    }
    return [title isEqualToString:@"源"] ||
           [title isEqualToString:@"Sources"] ||
           [title isEqualToString:@"Source"];
}

static void LCSourcesRemoveOverlay(void) {
    if (!LCSourcesOverlayVC) return;
    [LCSourcesOverlayVC willMoveToParentViewController:nil];
    [LCSourcesOverlayVC.view removeFromSuperview];
    [LCSourcesOverlayVC removeFromParentViewController];
    LCSourcesOverlayVC = nil;
}

// MARK: - Intercept tab installation (no native-page flash)
//
// Same approach as RainHuih/LCAppUpdater: swizzle the tab bar
// controller's setViewControllers so the stock Sources VC is
// swapped for ours synchronously, before it can ever display.

static NSArray *LCSourcesFilterTabs(NSArray *vcs) {
    NSMutableArray *result = nil;
    for (NSUInteger i = 0; i < vcs.count; i++) {
        UIViewController *candidate = vcs[i];
        if (candidate == LCSourcesOverlayVC) continue;
        NSString *title = candidate.tabBarItem.title ?: @"";
        if (![title isEqualToString:@"源"] &&
            ![title isEqualToString:@"Sources"] &&
            ![title isEqualToString:@"Source"]) continue;
        if (!result) result = [vcs mutableCopy];
        if (!LCSourcesOverlayVC) {
            LCSourcesOverlayVC = LCSourcesTabViewController();
        }
        LCSourcesOverlayVC.tabBarItem = candidate.tabBarItem;
        result[i] = LCSourcesOverlayVC;
    }
    return result ?: vcs;
}

static void (*LCSourcesOrigSetVCs)(id, SEL, NSArray *);
static void LCSourcesSetVCs(id self, SEL _cmd, NSArray *vcs) {
    LCSourcesOrigSetVCs(self, _cmd, LCSourcesFilterTabs(vcs));
}
static void (*LCSourcesOrigSetVCsAnim)(id, SEL, NSArray *, BOOL);
static void LCSourcesSetVCsAnim(id self, SEL _cmd, NSArray *vcs,
                                BOOL animated) {
    LCSourcesOrigSetVCsAnim(self, _cmd, LCSourcesFilterTabs(vcs),
                            animated);
}

// Intercept selection itself: swap the stock Sources VC for
// ours before the tab switch happens, so the native page
// never gets a frame on screen.
static void (*LCSourcesOrigSetSelectedVC)(id, SEL, UIViewController *);
static void LCSourcesSetSelectedVC(id self, SEL _cmd,
                                   UIViewController *vc) {
    UITabBarController *tab = (UITabBarController *)self;
    NSArray *filtered = LCSourcesFilterTabs(tab.viewControllers ?: @[]);
    if (filtered != tab.viewControllers && LCSourcesOrigSetVCs) {
        LCSourcesOrigSetVCs(self, @selector(setViewControllers:),
                            filtered);
    }
    if (vc && vc != LCSourcesOverlayVC && LCSourcesOverlayVC &&
        [filtered containsObject:LCSourcesOverlayVC] &&
        ![filtered containsObject:vc]) {
        vc = LCSourcesOverlayVC;
    }
    LCSourcesOrigSetSelectedVC(self, _cmd, vc);
}
static void (*LCSourcesOrigSetSelectedIndex)(id, SEL, NSUInteger);
static void LCSourcesSetSelectedIndex(id self, SEL _cmd,
                                      NSUInteger index) {
    UITabBarController *tab = (UITabBarController *)self;
    NSArray *filtered = LCSourcesFilterTabs(tab.viewControllers ?: @[]);
    if (filtered != tab.viewControllers && LCSourcesOrigSetVCs) {
        LCSourcesOrigSetVCs(self, @selector(setViewControllers:),
                            filtered);
    }
    LCSourcesOrigSetSelectedIndex(self, _cmd, index);
}

static NSMutableSet *LCSourcesHookedClasses = nil;
static void LCSourcesHookTabClass(Class cls) {
    if (!cls) return;
    if (!LCSourcesHookedClasses) {
        LCSourcesHookedClasses = [NSMutableSet set];
    }
    NSString *name = NSStringFromClass(cls);
    if ([LCSourcesHookedClasses containsObject:name]) return;
    [LCSourcesHookedClasses addObject:name];
    Method m1 = class_getInstanceMethod(
        cls, @selector(setViewControllers:));
    if (m1) {
        LCSourcesOrigSetVCs = (void *)method_getImplementation(m1);
        method_setImplementation(m1, (IMP)LCSourcesSetVCs);
    }
    Method m2 = class_getInstanceMethod(
        cls, @selector(setViewControllers:animated:));
    if (m2) {
        LCSourcesOrigSetVCsAnim =
            (void *)method_getImplementation(m2);
        method_setImplementation(m2, (IMP)LCSourcesSetVCsAnim);
    }
    if (!LCSourcesOrigSetSelectedVC) {
        Method m3 = class_getInstanceMethod(
            cls, @selector(setSelectedViewController:));
        if (m3) {
            LCSourcesOrigSetSelectedVC =
                (void *)method_getImplementation(m3);
            method_setImplementation(m3, (IMP)LCSourcesSetSelectedVC);
        }
    }
    if (!LCSourcesOrigSetSelectedIndex) {
        Method m4 = class_getInstanceMethod(
            cls, @selector(setSelectedIndex:));
        if (m4) {
            LCSourcesOrigSetSelectedIndex =
                (void *)method_getImplementation(m4);
            method_setImplementation(m4, (IMP)LCSourcesSetSelectedIndex);
        }
    }
}

static void LCSourcesScan(UIViewController *vc);
// Cover-mask: intercept the stock Sources page's viewWillAppear
// and hide it synchronously before first display, so the cold
// start flash never reaches the screen. The scan then swaps in
// our VC; the stock page stays hidden underneath.
static void (*LCSourcesOrigViewWillAppear)(id, SEL, BOOL);
static void LCSourcesViewWillAppear(id self, SEL _cmd, BOOL animated) {
    UIViewController *vc = (UIViewController *)self;
    NSString *title = vc.tabBarItem.title ?: @"";
    BOOL isStockSources =
        ([title isEqualToString:@"源"] ||
         [title isEqualToString:@"Sources"] ||
         [title isEqualToString:@"Source"]) &&
        vc != LCSourcesOverlayVC;
    if (isStockSources) {
        vc.view.hidden = YES;
        // Replace synchronously, before anything is displayed,
        // and make sure our page itself is never left hidden.
        for (UIScene *scene in
                 UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            for (UIWindow *window in ((UIWindowScene *)scene).windows) {
                LCSourcesScan(window.rootViewController);
            }
        }
        if (LCSourcesOverlayVC) {
            LCSourcesOverlayVC.view.hidden = NO;
        }
        vc.view.hidden = NO;
    }
    LCSourcesOrigViewWillAppear(self, _cmd, animated);
}
static void LCSourcesHookViewWillAppear(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Method m = class_getInstanceMethod(
            [UIViewController class], @selector(viewWillAppear:));
        LCSourcesOrigViewWillAppear =
            (void *)method_getImplementation(m);
        method_setImplementation(m, (IMP)LCSourcesViewWillAppear);
    });
}

static void LCSourcesScan(UIViewController *vc) {
    if (!vc) return;
    if ([vc isKindOfClass:[UITabBarController class]]) {
        UITabBarController *tab = (UITabBarController *)vc;
        LCSourcesHookTabClass(tab.class);
        UIViewController *selected = tab.selectedViewController;
        NSUInteger index = [tab.viewControllers indexOfObject:selected];
        if (selected && index != NSNotFound &&
            LCSourcesIsStockSources(selected, tab, index)) {
            if (!LCSourcesOverlayVC ||
                LCSourcesOverlayVC.parentViewController != selected) {
                if (LCSourcesOverlayVC.parentViewController != nil) {
                    LCSourcesRemoveOverlay();
                }
                if (!LCSourcesOverlayVC) {
                    LCSourcesOverlayVC = LCSourcesTabViewController();
                }
                [selected addChildViewController:LCSourcesOverlayVC];
                LCSourcesOverlayVC.view.frame = selected.view.bounds;
                LCSourcesOverlayVC.view.autoresizingMask =
                    UIViewAutoresizingFlexibleWidth |
                    UIViewAutoresizingFlexibleHeight;
                [selected.view addSubview:LCSourcesOverlayVC.view];
                [LCSourcesOverlayVC didMoveToParentViewController:selected];
            } else {
                [selected.view bringSubviewToFront:LCSourcesOverlayVC.view];
            }
        } else if (LCSourcesOverlayVC &&
                   LCSourcesOverlayVC.parentViewController != nil &&
                   LCSourcesOverlayVC.parentViewController != selected) {
            // Another tab is showing; keep overlay attached to the
            // (hidden) sources tab so it is instant on return.
        }
    }
    for (UIViewController *child in vc.childViewControllers) {
        if (child != LCSourcesOverlayVC) LCSourcesScan(child);
    }
    if (vc.presentedViewController) LCSourcesScan(vc.presentedViewController);
}

static void LCSourcesStartOverlay(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        LCSourcesHookTabClass([UITabBarController class]);
        NSTimer *timer = [NSTimer
            scheduledTimerWithTimeInterval:0.05
                                   repeats:YES
                                     block:^(NSTimer *t) {
            for (UIScene *scene in
                     UIApplication.sharedApplication.connectedScenes) {
                if (![scene isKindOfClass:[UIWindowScene class]]) continue;
                for (UIWindow *window in ((UIWindowScene *)scene).windows) {
                    LCSourcesScan(window.rootViewController);
                }
            }
        }];
        [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
        // Prewarm the SwiftUI overlay while idle so the first tap
        // on the Sources tab does not pay hosting-controller and
        // view-tree construction cost.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     (int64_t)(2 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (!LCSourcesOverlayVC) {
                LCSourcesOverlayVC = LCSourcesTabViewController();
                [LCSourcesOverlayVC loadViewIfNeeded];
                [LCSourcesOverlayVC.view layoutIfNeeded];
            }
        });
    });
}

const char *LCSourcesOwnPath(void) {
    Dl_info info;
    if (dladdr((const void *)&LCSourcesOwnPath, &info) && info.dli_fname) {
        return info.dli_fname;
    }
    return NULL;
}
