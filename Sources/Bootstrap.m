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

static void LCSourcesStartHidingStockTab(void);

__attribute__((constructor))
static void LCSourcesConstructor(void) {
    Dl_info info;
    if (!dladdr((const void *)&LCSourcesConstructor, &info) || !info.dli_fname) return;
    NSString *parent = [@(info.dli_fname).stringByDeletingLastPathComponent lastPathComponent];
    if (![parent isEqualToString:@"UIAddOns"]) return;
    Class helper = NSClassFromString(@"LCUITweakHelper");
    if (!helper || !LCSourcesIsPrimaryLiveContainer()) return;
    NSString *language = NSLocale.preferredLanguages.firstObject ?: @"";
    [helper registerTabBarItem:^UIViewController *{
        return LCSourcesTabViewController();
    } tag:@"lcsources"
     tabBarText:[language hasPrefix:@"zh"] ? @"源" : @"Sources"
     tabBarSystemImage:@"square.grid.2x2"];
    LCSourcesStartHidingStockTab();
}

// MARK: - Hide LiveContainer's stock Sources tab
//
// SwiftUI's TabView is backed by a UITabBarController. Periodically
// scan for it and drop the stock Sources tab (title 源/Sources),
// keeping ours (marked with accessibilityIdentifier LCSourcesTab).
// The scan repeats because SwiftUI may rebuild the tab list.

static void LCSourcesScan(UIViewController *vc) {
    if (!vc) return;
    if ([vc isKindOfClass:[UITabBarController class]]) {
        UITabBarController *tab = (UITabBarController *)vc;
        NSMutableArray *kept = [NSMutableArray array];
        BOOL removed = NO;
        for (UIViewController *child in tab.viewControllers) {
            NSString *title = child.tabBarItem.title ?: @"";
            BOOL isStockSources =
                [title isEqualToString:@"源"] ||
                [title isEqualToString:@"Sources"] ||
                [title isEqualToString:@"Source"];
            BOOL isOurs = [child.view.accessibilityIdentifier
                isEqualToString:@"LCSourcesTab"];
            // Our tab may be wrapped; check descendants too.
            if (!isOurs) {
                for (UIViewController *sub in child.childViewControllers) {
                    if ([sub.view.accessibilityIdentifier
                            isEqualToString:@"LCSourcesTab"]) {
                        isOurs = YES;
                        break;
                    }
                }
            }
            if (isStockSources && !isOurs) {
                removed = YES;
            } else {
                [kept addObject:child];
            }
        }
        if (removed && kept.count > 0) {
            UIViewController *selected = tab.selectedViewController;
            tab.viewControllers = kept;
            if ([kept containsObject:selected]) {
                tab.selectedViewController = selected;
            }
        }
    }
    for (UIViewController *child in vc.childViewControllers) {
        LCSourcesScan(child);
    }
    if (vc.presentedViewController) LCSourcesScan(vc.presentedViewController);
}

static void LCSourcesStartHidingStockTab(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSTimer *timer = [NSTimer
            scheduledTimerWithTimeInterval:0.5
                                   repeats:YES
                                     block:^(NSTimer *t) {
            for (UIWindow *window in UIApplication.sharedApplication.windows) {
                LCSourcesScan(window.rootViewController);
            }
        }];
        [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
    });
}
