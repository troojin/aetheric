#import "runtime/network/Networking.h"

@implementation AethericHTTPResponse
@end

@interface AethericWebSocketClient ()
@property (nonatomic, strong) NSURLSession *session;
@property (nonatomic, strong) NSURLSessionWebSocketTask *task;
@property (nonatomic, assign) BOOL openState;
@end

@implementation AethericWebSocketClient

- (BOOL)isOpen {
    return self.openState;
}

+ (nullable instancetype)connectToURLString:(NSString *)urlString
                                    headers:(nullable NSDictionary<NSString *, NSString *> *)headers {
    NSURL *url = [NSURL URLWithString:urlString ?: @""];
    if (!url) {
        return nil;
    }
    AethericWebSocketClient *client = [[AethericWebSocketClient alloc] init];
    NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration defaultSessionConfiguration];
    client.session = [NSURLSession sessionWithConfiguration:cfg];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    for (NSString *k in headers) {
        [req setValue:headers[k] forHTTPHeaderField:k];
    }
    client.task = [client.session webSocketTaskWithRequest:req];
    client.openState = YES;
    [client.task resume];
    [client scheduleReceive];
    return client;
}

- (void)scheduleReceive {
    if (!self.openState || !self.task) {
        return;
    }
    __weak AethericWebSocketClient *weakSelf = self;
    [self.task receiveMessageWithCompletionHandler:^(NSURLSessionWebSocketMessage *message, NSError *error) {
        AethericWebSocketClient *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        if (error) {
            strongSelf.openState = NO;
            if (strongSelf.onError) {
                strongSelf.onError(error.localizedDescription ?: @"WebSocket error");
            }
            if (strongSelf.onClose) {
                strongSelf.onClose();
            }
            return;
        }
        if (message.type == NSURLSessionWebSocketMessageTypeString && message.string) {
            if (strongSelf.onMessage) {
                strongSelf.onMessage(message.string);
            }
        } else if (message.type == NSURLSessionWebSocketMessageTypeData && message.data) {
            NSString *str = [[NSString alloc] initWithData:message.data encoding:NSUTF8StringEncoding];
            if (!str) {
                str = [[NSString alloc] initWithData:message.data encoding:NSISOLatin1StringEncoding];
            }
            if (str && strongSelf.onMessage) {
                strongSelf.onMessage(str);
            }
        }
        [strongSelf scheduleReceive];
    }];
}

- (void)sendText:(NSString *)text {
    if (!self.openState || !self.task) {
        return;
    }
    NSURLSessionWebSocketMessage *msg = [[NSURLSessionWebSocketMessage alloc] initWithString:(text ?: @"")];
    [self.task sendMessage:msg completionHandler:^(NSError *error) {
    }];
}

- (void)close {
    if (!self.openState) {
        return;
    }
    self.openState = NO;
    [self.task cancelWithCloseCode:NSURLSessionWebSocketCloseCodeNormalClosure reason:nil];
    [self.session invalidateAndCancel];
    self.task = nil;
    self.session = nil;
    if (self.onClose) {
        self.onClose();
    }
}

@end

@implementation AethericNetworking

+ (AethericHTTPResponse *)performRequestWithURL:(NSString *)urlString
                                         method:(nullable NSString *)method
                                        headers:(nullable NSDictionary<NSString *, NSString *> *)headers
                                           body:(nullable NSString *)body {
    NSData *bodyData = (body.length > 0) ? [body dataUsingEncoding:NSUTF8StringEncoding] : nil;
    return [self performRequestWithURL:urlString method:method headers:headers bodyData:bodyData];
}

+ (AethericHTTPResponse *)performRequestWithURL:(NSString *)urlString
                                         method:(nullable NSString *)method
                                        headers:(nullable NSDictionary<NSString *, NSString *> *)headers
                                       bodyData:(nullable NSData *)bodyData {
    AethericHTTPResponse *resp = [[AethericHTTPResponse alloc] init];
    resp.success = NO;
    resp.statusCode = 0;
    resp.statusMessage = @"";
    resp.headers = @{};
    resp.body = @"";
    resp.rawBody = [NSData data];

    NSURL *url = [NSURL URLWithString:urlString ?: @""];
    if (!url) {
        resp.statusMessage = @"Invalid URL";
        return resp;
    }

    NSString *host = url.host.lowercaseString ?: @"";
    BOOL isLoopback = ([host isEqualToString:@"127.0.0.1"] || [host isEqualToString:@"localhost"] || [host isEqualToString:@"::1"]);
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = (method.length > 0 ? method.uppercaseString : @"GET");
    req.timeoutInterval = isLoopback ? 1.0 : 20.0;
    req.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    for (NSString *k in headers) {
        id v = headers[k];
        if ([v isKindOfClass:[NSString class]]) {
            [req setValue:(NSString *)v forHTTPHeaderField:k];
        }
    }
    if (bodyData.length > 0) {
        req.HTTPBody = bodyData;
    }

    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (!error && [response isKindOfClass:[NSHTTPURLResponse class]]) {
            NSHTTPURLResponse *http = (NSHTTPURLResponse *)response;
            resp.statusCode = http.statusCode;
            resp.statusMessage = [NSHTTPURLResponse localizedStringForStatusCode:http.statusCode] ?: @"";
            resp.success = (http.statusCode >= 200 && http.statusCode < 300);
            NSMutableDictionary<NSString *, NSString *> *hdrs = [NSMutableDictionary dictionary];
            for (id hk in http.allHeaderFields) {
                id hv = http.allHeaderFields[hk];
                hdrs[[hk description]] = [hv description];
            }
            resp.headers = hdrs;
            if (data.length > 0) {
                resp.rawBody = data;
                NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
                if (!text) {
                    text = [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
                }
                resp.body = text ?: @"";
            }
        } else if (error) {
            resp.statusMessage = error.localizedDescription ?: @"Request failed";
        }
        dispatch_semaphore_signal(sem);
    }];
    [task resume];
    long timedOut = dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)((isLoopback ? 1500LL : 22000LL) * NSEC_PER_MSEC)));
    if (timedOut) {
        [task cancel];
        AethericHTTPResponse *fail = [[AethericHTTPResponse alloc] init];
        fail.success = NO;
        fail.statusCode = 0;
        fail.statusMessage = @"Request timed out";
        fail.headers = @{};
        fail.body = @"";
        fail.rawBody = [NSData data];
        return fail;
    }
    return resp;
}

@end
