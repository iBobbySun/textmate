#import "HOBrowserView.h"
#import "HOWebViewDelegateHelper.h"
#import "HOStatusBar.h"
#import <OakAppKit/OakUIConstructionFunctions.h>

static NSString* EscapeHTML (NSString* str)
{
	return [[[str stringByReplacingOccurrencesOfString:@"&" withString:@"&amp;"] stringByReplacingOccurrencesOfString:@"<" withString:@"&lt;"] stringByReplacingOccurrencesOfString:@"\"" withString:@"&quot;"];
}

static void ShowLoadErrorForURL (WKWebView* webView, NSURL* url, NSError* error)
{
	NSString* options  = [[url scheme] isEqualToString:@"file"] ? @" -R" : @"";
	NSString* errorMsg = [NSString stringWithFormat:@"<title>Load Error</title><h1>Load Error</h1><p>WebKit reported <em>%@</em> while loading <tt><a href=\"#\" onClick=\"javascript:TextMate.system('/usr/bin/open%@ &quot;%@&quot;', null)\">%@</a></tt>.</p>", EscapeHTML([error localizedDescription]), options, EscapeHTML([url absoluteString]), EscapeHTML([url absoluteString])];
	[webView loadHTMLString:errorMsg baseURL:[NSURL fileURLWithPath:NSTemporaryDirectory()]];
}

@interface HOBrowserView ()
@property (nonatomic, readwrite) WKWebView* webView;
@property (nonatomic, readwrite) HOStatusBar* statusBar;
@property (nonatomic) HOWebViewDelegateHelper* webViewDelegateHelper;
@property (nonatomic) BOOL updatesProgress;
@end

@implementation HOBrowserView
- (instancetype)initWithFrame:(NSRect)frame
{
	return [self initWithFrame:frame configuration:nil];
}

- (instancetype)initWithFrame:(NSRect)frame configuration:(WKWebViewConfiguration*)configuration
{
	if(self = [super initWithFrame:frame])
	{
		WKWebViewConfiguration* config = configuration ?: [WKWebViewConfiguration new];
		if(!configuration)
			config.preferences.javaScriptCanOpenWindowsAutomatically = YES;

		[self configureWebViewConfiguration:config];
		_webView = [[WKWebView alloc] initWithFrame:NSZeroRect configuration:config];
		_webView.navigationDelegate = self;

		_statusBar = [[HOStatusBar alloc] initWithFrame:NSZeroRect];
		_statusBar.delegate = _webView;

		_webViewDelegateHelper          = [HOWebViewDelegateHelper new];
		_webViewDelegateHelper.delegate = _statusBar;
		_webView.UIDelegate             = _webViewDelegateHelper;

		[_webView addObserver:self forKeyPath:@"estimatedProgress" options:NSKeyValueObservingOptionNew context:NULL];
		[_webView addObserver:self forKeyPath:@"canGoBack"        options:NSKeyValueObservingOptionNew context:NULL];
		[_webView addObserver:self forKeyPath:@"canGoForward"     options:NSKeyValueObservingOptionNew context:NULL];

		NSDictionary* views = @{
			@"webView":   _webView,
			@"statusBar": _statusBar
		};

		OakAddAutoLayoutViewsToSuperview([views allValues], self);

		[self addConstraints:[NSLayoutConstraint constraintsWithVisualFormat:@"H:|[webView(>=10)]|"            options:0                                                      metrics:nil views:views]];
		[self addConstraints:[NSLayoutConstraint constraintsWithVisualFormat:@"V:|[webView(>=10)][statusBar]|" options:NSLayoutFormatAlignAllLeft|NSLayoutFormatAlignAllRight metrics:nil views:views]];
	}
	return self;
}

- (void)configureWebViewConfiguration:(WKWebViewConfiguration*)configuration
{
}

- (NSString*)mainFrameTitle
{
	return self.webView.title ?: self.webView.URL.absoluteString ?: @"";
}

- (BOOL)needsNewWebView
{
	return _webViewDelegateHelper.needsNewWebView;
}

- (void)setSynchronousSystemHandler:(NSDictionary* (^)(NSString* command))handler
{
	_webViewDelegateHelper.synchronousSystemHandler = handler;
}

- (void)closeBrowser
{
	if(![self.webView tryToPerform:@selector(toggleHTMLOutput:) with:self])
		[self.webView tryToPerform:@selector(performClose:) with:self];
	_webViewDelegateHelper.needsNewWebView = YES;
}

- (void)observeValueForKeyPath:(NSString*)keyPath ofObject:(id)object change:(NSDictionary*)change context:(void*)context
{
	if(object != _webView)
		return;
	if([keyPath isEqualToString:@"estimatedProgress"])
	{
		if(self.updatesProgress)
			self.statusBar.progress = _webView.estimatedProgress;
	}
	else if([keyPath isEqualToString:@"canGoBack"])
	{
		self.statusBar.canGoBack = _webView.canGoBack;
	}
	else if([keyPath isEqualToString:@"canGoForward"])
	{
		self.statusBar.canGoForward = _webView.canGoForward;
	}
}

- (void)dealloc
{
	[_webView removeObserver:self forKeyPath:@"estimatedProgress"];
	[_webView removeObserver:self forKeyPath:@"canGoBack"];
	[_webView removeObserver:self forKeyPath:@"canGoForward"];
	[self setUpdatesProgress:NO];
	_webView.navigationDelegate = nil;
	_webView.UIDelegate        = nil;
	[_webView stopLoading];
}

- (void)setUpdatesProgress:(BOOL)flag
{
	_updatesProgress = flag;
	if(flag)
		self.statusBar.progress = _webView.estimatedProgress;
}

// ==============
// = Key Events =
// ==============

/*
Since the webView is typically the first responder, the path for key events is as follows:

For keyDown:
	webView
	HOBrowserView
	OakHTMLOutputView
	NSWindow

For performKeyEquivalent:
	NSWindow
	OakHTMLOutputView
	HOBrowserView
	webView

A webView default implementation passes all key events, including potential key equivalents (except ESC),
to the webpage so that it may have a chance to respond. Unfortunately, we cannot know if these events are
handled so the events are still forwarded down their respective chains as shown above. So to avoid the
NSBeep when hitting the end of the responder chain, we let HOBrowserView swallow all key events. This is
safe since performKeyEquivalent: is called first, which leads to another problem: we can pass
the key event back to the webView (minus the modifier). Therefore, we also terminate the above chain for
performKeyEquivalent: by overriding the method here and returning just NO. Note: that if none of the views
in the hierachy returns YES, the key (equivalent) event is then passed to the menus.
*/

- (BOOL)performKeyEquivalent
{
	return NO;
}

- (void)keyDown:(NSEvent*)anEvent
{

}

// =========
// = Swipe =
// =========

- (BOOL)wantsScrollEventsForSwipeTrackingOnAxis:(NSEventGestureAxis)axis
{
	return axis == NSEventGestureAxisHorizontal;
}

- (void)scrollWheel:(NSEvent*)anEvent
{
	if(![NSEvent isSwipeTrackingFromScrollEventsEnabled] || [anEvent phase] == NSEventPhaseNone || fabs([anEvent scrollingDeltaX]) <= fabs([anEvent scrollingDeltaY]))
		return;

	[anEvent trackSwipeEventWithOptions:0 dampenAmountThresholdMin:(_webView.canGoForward ? -1 : 0) max:(_webView.canGoBack ? +1 : 0) usingHandler:^(CGFloat gestureAmount, NSEventPhase phase, BOOL isComplete, BOOL* stop) {
		if(phase == NSEventPhaseBegan)
		{
			// Setup animation overlay layers
		}

		// Update animation overlay to match gestureAmount

		if(phase == NSEventPhaseEnded)
		{
			if(gestureAmount > 0 && _webView.canGoBack)
				[_webView goBack:self];
			else if(gestureAmount < 0 && _webView.canGoForward)
				[_webView goForward:self];
		}

		if(isComplete)
		{
			// Tear down animation overlay here
		}
	}];
}

// ==================
// = Navigation API =
// ==================

- (void)webView:(WKWebView*)sender didStartProvisionalNavigation:(WKNavigation*)navigation
{
	_statusBar.busy = YES;
	[self setUpdatesProgress:YES];
}

- (void)webView:(WKWebView*)sender didFinishNavigation:(WKNavigation*)navigation
{
	_statusBar.canGoBack    = sender.canGoBack;
	_statusBar.canGoForward = sender.canGoForward;
	_statusBar.busy         = NO;
	_statusBar.progress     = 0;
}

- (void)webView:(WKWebView*)sender didFailProvisionalNavigation:(WKNavigation*)navigation withError:(NSError*)error
{
	NSURL* url = error.userInfo[NSURLErrorFailingURLErrorKey] ?: sender.URL ?: [NSURL URLWithString:@"about:blank"];
	ShowLoadErrorForURL(sender, url, error);
	[self webView:sender didFinishNavigation:navigation];
}

- (void)webView:(WKWebView*)sender didFailNavigation:(WKNavigation*)navigation withError:(NSError*)error
{
	NSURL* url = error.userInfo[NSURLErrorFailingURLErrorKey] ?: sender.URL ?: [NSURL URLWithString:@"about:blank"];
	ShowLoadErrorForURL(sender, url, error);
	[self webView:sender didFinishNavigation:navigation];
}

- (void)webView:(WKWebView*)webView decidePolicyForNavigationAction:(WKNavigationAction*)navigationAction decisionHandler:(void(^)(WKNavigationActionPolicy))decisionHandler
{
	NSURLRequest* request = navigationAction.request;
	BOOL isNewWindow = navigationAction.targetFrame == nil;
	BOOL isMainFrame = isNewWindow || navigationAction.targetFrame.isMainFrame;

	if(isMainFrame && !isNewWindow)
	{
		NSURLRequest* rewritten = [_webViewDelegateHelper rewriteRequest:request];
		if(rewritten && ![rewritten.URL isEqual:request.URL])
		{
			decisionHandler(WKNavigationActionPolicyCancel);
			[webView loadRequest:rewritten];
			return;
		}
	}

	NSString* scheme = request.URL.scheme.lowercaseString;
	if([@[ @"about", @"data", @"blob", @"file", @"http", @"https", @"tm-file", @"x-txmt-filehandle" ] containsObject:scheme])
	{
		decisionHandler(WKNavigationActionPolicyAllow);
	}
	else
	{
		decisionHandler(WKNavigationActionPolicyCancel);
		NSURL* url = request.URL;
		if([[url scheme] isEqualToString:@"txmt"])
		{
			[NSApp sendAction:@selector(handleTxMtURL:) to:nil from:url];
		}
		else if(url)
		{
			[NSWorkspace.sharedWorkspace openURL:url];
		}
	}
}
@end
