#import <oak/webkit.h>

@protocol HOWebViewDelegateHelperProtocol
@property (nonatomic) NSString* statusText;
@end

@interface HOWebViewDelegateHelper : NSObject <WKUIDelegate>
@property (nonatomic, weak) id /*<HOWebViewDelegateHelperProtocol>*/ delegate;
@property (nonatomic) BOOL needsNewWebView;
@property (nonatomic, copy) NSDictionary* (^synchronousSystemHandler)(NSString* command);

- (NSURLRequest*)rewriteRequest:(NSURLRequest*)request;
@end
