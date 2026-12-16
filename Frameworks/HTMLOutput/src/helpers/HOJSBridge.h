#import <oak/webkit.h>
#include <map>
#include <string>

@protocol HOJSBridgeDelegate
@property (nonatomic, getter = isBusy) BOOL busy;
@property (nonatomic) CGFloat progress;
@property (nonatomic) NSString* statusText;
@end

@interface HOJSBridge : NSObject <WKScriptMessageHandler>
@property (nonatomic, weak) id <HOJSBridgeDelegate> delegate;
@property (nonatomic, weak) WKWebView* webView;
@property (nonatomic, copy) void (^scrollHandler)(double y);
@property (nonatomic) BOOL acceptsMessages;

- (instancetype)initWithWebView:(WKWebView*)aWebView;
- (void)setEnvironment:(const std::map<std::string, std::string>&)variables;
- (std::map<std::string, std::string> const&)environment;

+ (NSString*)userScriptSource;
- (void)enqueueJavaScript:(NSString*)script;
- (void)dispatchFrameEvent:(NSString*)event commandIdentifier:(NSInteger)identifier payload:(NSDictionary*)payload;
- (void)shellCommandDidExit:(id)aCommand;
- (NSDictionary*)runSynchronousSystemCommand:(NSString*)aCommand;
@end
