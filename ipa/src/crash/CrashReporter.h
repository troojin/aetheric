#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface AethericCrashReporter : NSObject

+ (void)install;
+ (void)rearm;
+ (void)setBreadcrumb:(const char *)tag;
+ (void)setLastExec:(NSString *)source;
+ (void)presentPendingCrashAlertIfNeeded;

@end

NS_ASSUME_NONNULL_END
