#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface AethericWebMenu : NSObject

+ (BOOL)active;
+ (void)setupWithRunHandler:(void (^ _Nullable)(NSString *source))handler;
+ (void)setRunHandler:(void (^ _Nullable)(NSString *source))handler;
+ (void)show;
+ (void)hide;
+ (void)toggle;
+ (void)toast:(NSString *)msg;
+ (void)log:(NSString *)msg;
+ (void)robloxLog:(NSString *)msg;
+ (void)unload;

@end

NS_ASSUME_NONNULL_END
