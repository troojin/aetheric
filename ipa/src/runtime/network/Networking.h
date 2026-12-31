#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface AethericHTTPResponse : NSObject

@property (nonatomic, assign) BOOL success;
@property (nonatomic, assign) NSInteger statusCode;
@property (nonatomic, copy) NSString *statusMessage;
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *headers;
@property (nonatomic, copy) NSString *body;
@property (nonatomic, copy) NSData *rawBody;

@end

@interface AethericWebSocketClient : NSObject

@property (nonatomic, copy, nullable) void (^onMessage)(NSString *message);
@property (nonatomic, copy, nullable) void (^onClose)(void);
@property (nonatomic, copy, nullable) void (^onError)(NSString *error);
@property (nonatomic, assign, readonly) BOOL isOpen;

+ (nullable instancetype)connectToURLString:(NSString *)urlString
                                    headers:(nullable NSDictionary<NSString *, NSString *> *)headers;
- (void)sendText:(NSString *)text;
- (void)close;

@end

@interface AethericNetworking : NSObject

+ (AethericHTTPResponse *)performRequestWithURL:(NSString *)urlString
                                         method:(nullable NSString *)method
                                        headers:(nullable NSDictionary<NSString *, NSString *> *)headers
                                           body:(nullable NSString *)body;

+ (AethericHTTPResponse *)performRequestWithURL:(NSString *)urlString
                                         method:(nullable NSString *)method
                                        headers:(nullable NSDictionary<NSString *, NSString *> *)headers
                                       bodyData:(nullable NSData *)bodyData;

@end

NS_ASSUME_NONNULL_END
