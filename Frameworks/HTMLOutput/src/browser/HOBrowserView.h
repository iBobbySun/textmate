#import <oak/webkit.h>
#import <oak/misc.h>

@class HOStatusBar;

@interface HOBrowserView : NSView <WKNavigationDelegate>
@property (nonatomic, readonly) WKWebView* webView;
@property (nonatomic, readonly) NSString* mainFrameTitle;
@property (nonatomic, readonly) BOOL needsNewWebView;
@property (nonatomic, readonly) HOStatusBar* statusBar;

- (instancetype)initWithFrame:(NSRect)frame configuration:(WKWebViewConfiguration*)configuration;
- (void)configureWebViewConfiguration:(WKWebViewConfiguration*)configuration;
- (void)setUpdatesProgress:(BOOL)flag;
- (void)setSynchronousSystemHandler:(NSDictionary* (^)(NSString* command))handler;
- (void)closeBrowser;
@end
