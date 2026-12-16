#import "HOWebViewDelegateHelper.h"
#import "HOBrowserView.h"
#import <OakAppKit/NSAlert Additions.h>
#import <OakFoundation/NSString Additions.h>
#import <io/path.h>
#import <oak/debug.h>

static NSString* const kUserDefaultsDefaultURLProtocolKey = @"defaultURLProtocol";
static NSString* const kSynchronousSystemPrompt           = @"__textmate_sync_system__";

static BOOL IsProtocolRelativeURL (NSURL* url)
{
	if([url.scheme hasPrefix:@"x-txmt"] && ![url.host isEqualToString:@"job"])
		return YES;

	if([url.scheme isEqualToString:@"file"] && url.host)
	{
		// If host has a dot and does not exist on disk then treat as protocol-relative URL
		if([url.host containsString:@"."] && ![NSFileManager.defaultManager fileExistsAtPath:[@"/" stringByAppendingPathComponent:url.host]])
			return YES;
	}

	return NO;
}

@implementation HOWebViewDelegateHelper
+ (void)initialize
{
	[NSUserDefaults.standardUserDefaults registerDefaults:@{
		kUserDefaultsDefaultURLProtocolKey: @"https",
	}];
}

- (NSURLRequest*)rewriteRequest:(NSURLRequest*)request
{
	if([[[request URL] scheme] isEqualToString:@"tm-file"])
	{
		NSString* fragment = [[request URL] fragment];
		request = [NSURLRequest requestWithURL:[NSURL URLWithString:[NSString stringWithFormat:@"file://localhost%@%s%@", [[[request URL] path] stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet], fragment ? "#" : "", fragment ?: @""]]];
	}

	if(IsProtocolRelativeURL([request URL]))
	{
		NSURLComponents* components = [NSURLComponents componentsWithURL:[request URL] resolvingAgainstBaseURL:YES];
		components.scheme = [NSUserDefaults.standardUserDefaults stringForKey:kUserDefaultsDefaultURLProtocolKey];
		request = [NSURLRequest requestWithURL:components.URL];
	}

	if([[request URL] isFileURL])
	{
		NSURL* redirectURL = [NSURL URLWithString:[NSString stringWithFormat:@"file://localhost%@?path=%@&error=1", [[[NSBundle bundleForClass:[self class]] pathForResource:@"error_not_found" ofType:@"html"] stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet], [[[request URL] path] stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLQueryAllowedCharacterSet]]];
		char const* path = [[request URL] fileSystemRepresentation];

		struct stat buf;
		if(path && stat(path, &buf) == 0)
		{
			if(S_ISREG(buf.st_mode) || S_ISLNK(buf.st_mode))
			{
				redirectURL = nil;
			}
			else if(S_ISDIR(buf.st_mode))
			{
				if(path::exists(path::join(path, "index.html")))
				{
					NSString* urlString = [[NSURL URLWithString:@"index.html" relativeToURL:[request URL]] absoluteString];
					if(NSString* query = [[request URL] query])
						urlString = [urlString stringByAppendingFormat:@"?%@", query];
					if(NSString* fragment = [[request URL] fragment])
						urlString = [urlString stringByAppendingFormat:@"#%@", fragment];
					redirectURL = [NSURL URLWithString:urlString];
				}
			}
		}

		if(redirectURL)
			request = [NSURLRequest requestWithURL:redirectURL];
	}

	return request;
}

// =====================
// = WKUIDelegate =
// =====================

- (void)showAlert:(NSAlert*)alert forWebView:(WKWebView*)webView completionHandler:(void(^)(NSModalResponse))handler
{
	if(webView.window)
		[alert beginSheetModalForWindow:webView.window completionHandler:handler];
	else
		handler([alert runModal]);
}

- (void)webView:(WKWebView*)webView runJavaScriptAlertPanelWithMessage:(NSString*)message initiatedByFrame:(WKFrameInfo*)frame completionHandler:(void(^)(void))completionHandler
{
	NSAlert* alert = [NSAlert tmAlertWithMessageText:NSLocalizedString(@"Script Message", @"JavaScript alert title") informativeText:message buttons:NSLocalizedString(@"OK", @"JavaScript alert confirmation"), nil];
	[self showAlert:alert forWebView:webView completionHandler:^(NSModalResponse code){ completionHandler(); }];
}

- (void)webView:(WKWebView*)webView runJavaScriptConfirmPanelWithMessage:(NSString*)message initiatedByFrame:(WKFrameInfo*)frame completionHandler:(void(^)(BOOL))completionHandler
{
	NSAlert* alert        = [[NSAlert alloc] init];
	alert.messageText     = NSLocalizedString(@"Script Message", @"JavaScript alert title");
	alert.informativeText = message;
	[alert addButtons:NSLocalizedString(@"OK", @"JavaScript alert confirmation"), NSLocalizedString(@"Cancel", @"JavaScript alert cancel"), nil];
	[self showAlert:alert forWebView:webView completionHandler:^(NSModalResponse code){ completionHandler(code == NSAlertFirstButtonReturn); }];
}

- (void)webView:(WKWebView*)webView runJavaScriptTextInputPanelWithPrompt:(NSString*)prompt defaultText:(NSString*)defaultText initiatedByFrame:(WKFrameInfo*)frame completionHandler:(void(^)(NSString*))completionHandler
{
	if([prompt isEqualToString:kSynchronousSystemPrompt])
	{
		NSDictionary* result = self.synchronousSystemHandler ? self.synchronousSystemHandler(defaultText ?: @"") : @{ @"outputString": @"", @"errorString": @"", @"status": @(-1) };
		NSData* data = [NSJSONSerialization dataWithJSONObject:result options:0 error:nil];
		completionHandler(data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"{}");
		return;
	}

	NSAlert* alert        = [[NSAlert alloc] init];
	alert.messageText     = NSLocalizedString(@"Script Message", @"JavaScript alert title");
	alert.informativeText = prompt ?: @"";
	[alert addButtons:NSLocalizedString(@"OK", @"JavaScript alert confirmation"), NSLocalizedString(@"Cancel", @"JavaScript alert cancel"), nil];

	NSTextField* input = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 240, 24)];
	input.stringValue = defaultText ?: @"";
	alert.accessoryView = input;
	alert.window.initialFirstResponder = input;

	[self showAlert:alert forWebView:webView completionHandler:^(NSModalResponse code){
		completionHandler(code == NSAlertFirstButtonReturn ? input.stringValue : nil);
	}];
}

- (void)webView:(WKWebView*)webView runOpenPanelWithParameters:(WKOpenPanelParameters*)parameters initiatedByFrame:(WKFrameInfo*)frame completionHandler:(void(^)(NSArray<NSURL*>*))completionHandler
{
	NSOpenPanel* panel = [NSOpenPanel openPanel];
	panel.allowsMultipleSelection = parameters.allowsMultipleSelection;
	[panel setDirectoryURL:[NSURL fileURLWithPath:NSHomeDirectory()]];
	if([panel runModal] == NSModalResponseOK)
		completionHandler(panel.URLs.count ? panel.URLs : nil);
	else
		completionHandler(nil);
}

- (WKWebView*)webView:(WKWebView*)webView createWebViewWithConfiguration:(WKWebViewConfiguration*)configuration forNavigationAction:(WKNavigationAction*)navigationAction windowFeatures:(WKWindowFeatures*)windowFeatures
{
	NSRect parentFrame = webView.window ? webView.window.frame : NSMakeRect(0, 0, NSWidth(NSZeroRect), NSHeight(NSZeroRect));
	NSPoint origin = webView.window ? [webView.window cascadeTopLeftFromPoint:NSMakePoint(NSMinX(parentFrame), NSMaxY(parentFrame))] : NSMakePoint(100, 100);
	if(webView.window)
		origin.y -= NSHeight(parentFrame);

	WKWebViewConfiguration* popupConfig = [configuration copy];
	[popupConfig.userContentController removeAllUserScripts];
	[popupConfig.userContentController removeScriptMessageHandlerForName:@"textMate"];

	HOBrowserView* view = [[HOBrowserView alloc] initWithFrame:NSZeroRect configuration:popupConfig];
	NSWindow* window = [[NSWindow alloc] initWithContentRect:(NSRect){origin, NSMakeSize(750, 800)}
	                                               styleMask:(NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskResizable|NSWindowStyleMaskMiniaturizable)
	                                                 backing:NSBackingStoreBuffered
	                                                   defer:NO];
	[window bind:NSTitleBinding toObject:view.webView withKeyPath:@"title" options:nil];
	[window setContentView:view];
	[window setReleasedWhenClosed:YES];
	__attribute__ ((unused)) CFTypeRef dummy = CFBridgingRetain(window);
	[window makeKeyAndOrderFront:self];

	return view.webView;
}

- (void)webViewDidClose:(WKWebView*)webView
{
	if(![webView tryToPerform:@selector(toggleHTMLOutput:) with:self])
		[webView tryToPerform:@selector(performClose:) with:self];
	self.needsNewWebView = YES;
}
@end
