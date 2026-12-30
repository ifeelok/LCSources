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
}
