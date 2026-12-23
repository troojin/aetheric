#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface ModMenuManager : NSObject

+ (void)setup;
+ (void)showMenu;
+ (void)hideMenu;
+ (void)toggleMenu;
+ (void)unloadMenu;
+ (BOOL)htmlMode;
+ (void)setHTMLMode:(BOOL)on;
+ (void)setOnRunScript:(void (^)(NSString *source))handler;
+ (void)showToast:(NSString *)message;
+ (void)appendLog:(NSString *)message;
+ (void)appendLog:(NSString *)message fullDetail:(nullable NSString *)fullDetail;
+ (void)appendRobloxLog:(NSString *)message;

@end

NS_ASSUME_NONNULL_END
