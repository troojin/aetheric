#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface AethericMenu : NSObject

+ (void)configure;
+ (void)onSessionStarted;
+ (void)onSessionEnded;
+ (void)trackStatEvent:(NSString *)eventType eventId:(NSString *)eventId;

@end

NS_ASSUME_NONNULL_END
