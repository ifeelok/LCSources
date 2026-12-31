// LCSources entry point: registers a redesigned "Sources" tab
// through LiveContainer's LCUITweakHelper Add-on channel.
// Only activates from Documents/Tweaks/UIAddOns in the LC host.
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#include <dlfcn.h>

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

static void LCSourcesScan(UIViewController *vc) {
    if (!vc) return;
    if ([vc isKindOfClass:[UITabBarController class]]) {
        UITabBarController *tab = (UITabBarController *)vc;
        // Attach to the stock Sources tab as soon as it exists,
        // selected or not, so it is already covered before the
        // user ever taps it (no native-page flash).
        UIViewController *selected = nil;
        NSUInteger index = NSNotFound;
        for (NSUInteger i = 0; i < tab.viewControllers.count; i++) {
            if (LCSourcesIsStockSources(tab.viewControllers[i], tab, i)) {
                selected = tab.viewControllers[i];
                index = i;
                break;
            }
        }
        if (selected) {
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
        NSTimer *timer = [NSTimer
            scheduledTimerWithTimeInterval:0.15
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
