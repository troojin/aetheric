#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface AethericCrashReporter : NSObject

+ (void)install;
+ (void)rearm;
+ (void)setBreadcrumb:(const char *)tag;
+ (void)setLastExec:(NSString *)source;
+ (void)recordLog:(NSString *)line;
+ (void)setRobloxAccount:(nullable NSString *)username displayName:(nullable NSString *)displayName userId:(int64_t)userId;
+ (void)presentPendingCrashAlertIfNeeded;
+ (void)reportExecError:(NSString *)kind message:(NSString *)message;

@end

NS_ASSUME_NONNULL_END
