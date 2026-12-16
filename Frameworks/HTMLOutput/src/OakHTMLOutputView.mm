#import "OakHTMLOutputView.h"
#import "browser/HOStatusBar.h"
#import "helpers/HOJSBridge.h"
#import "helpers/add_to_buffer.h"
#import <OakFoundation/OakFoundation.h>
#import <OakFoundation/NSString Additions.h>
#import <OakAppKit/NSAlert Additions.h>
#import <OakSystem/process.h>
#import <oak/debug.h>

static NSString* JSStringLiteral (NSString* str)
{
	NSData* data = [NSJSONSerialization dataWithJSONObject:@[ str ?: @"" ] options:0 error:nil];
	NSString* json = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"[\"\"]";
	NSString* res = [json substringWithRange:NSMakeRange(1, json.length - 2)];
	res = [res stringByReplacingOccurrencesOfString:[NSString stringWithFormat:@"%C", (unichar)0x2028] withString:@"\\u2028"];
	res = [res stringByReplacingOccurrencesOfString:[NSString stringWithFormat:@"%C", (unichar)0x2029] withString:@"\\u2029"];
	return res;
}

@interface HOStatusBar (BusyAndProgressProperties) <HOJSBridgeDelegate>
@end

@interface OakHTMLOutputView ()
{
	std::string _htmlBuffer;
}
@property (nonatomic, getter = isRunningCommand, readwrite) BOOL runningCommand;
@property (nonatomic) HOJSBridge* bridge;
@property (nonatomic) std::map<std::string, std::string> environment;
@property (nonatomic, getter = isVisible) BOOL visible;
@property (nonatomic) BOOL usingWrapper;
@property (nonatomic) BOOL wrapperReady;
@property (nonatomic) BOOL streamClosed;
@property (nonatomic) BOOL streamCloseSent;
@property (nonatomic) BOOL streamCancelled;
@property (nonatomic) NSMutableString* pendingHTML;
@property (nonatomic, copy) NSString* processName;
@property (nonatomic, weak) id command;
@property (nonatomic) NSFileHandle* outputFileHandle;
@property (nonatomic) pid_t outputProcessIdentifier;
@property (nonatomic) BOOL autoScrolls;
@property (nonatomic) double pendingScrollY;
@property (nonatomic) double lastScrollY;
@end

@implementation OakHTMLOutputView
- (void)configureWebViewConfiguration:(WKWebViewConfiguration*)configuration
{
	[super configureWebViewConfiguration:configuration];
	_bridge = [[HOJSBridge alloc] initWithWebView:nil];
	[configuration.userContentController addScriptMessageHandler:_bridge name:@"textMate"];
	[configuration.userContentController addUserScript:[[WKUserScript alloc] initWithSource:[HOJSBridge userScriptSource] injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:NO]];
}

+ (NSSet*)keyPathsForValuesAffectingMainFrameTitle
{
	return [NSSet setWithObjects:@"webView.title", nil];
}

- (instancetype)initWithFrame:(NSRect)aRect
{
	if(self = [super initWithFrame:aRect])
	{
		_reusable = YES;
		_pendingHTML = [NSMutableString string];
		_bridge.webView = self.webView;
		_bridge.delegate = self.statusBar;
		__weak OakHTMLOutputView* weakSelf = self;
		_bridge.scrollHandler = ^(double y){
			if(OakHTMLOutputView* strongSelf = weakSelf)
				strongSelf.lastScrollY = y;
		};
		[self setSynchronousSystemHandler:^NSDictionary*(NSString* command){
			OakHTMLOutputView* strongSelf = weakSelf;
			if(!strongSelf || strongSelf.disableJavaScriptAPI)
				return @{ @"outputString": @"", @"errorString": @"", @"status": @(-1) };
			return [strongSelf.bridge runSynchronousSystemCommand:command];
		}];
	}
	return self;
}

- (void)dealloc
{
	[self setSynchronousSystemHandler:nil];
}

- (NSString*)wrapperHTMLWithAutoScroll:(BOOL)flag disableJavaScriptAPI:(BOOL)disableFlag
{
	return [NSString stringWithFormat:
		@"<!DOCTYPE html><html><head><meta charset='utf-8'><script>window.__tmAutoScroll = %@; window.__tmDisableJavascriptAPI = %@;</script>"
		 "<style>html,body{margin:0;padding:0;width:100%%;height:100%%;overflow:hidden}iframe{display:block;width:100%%;height:100%%;border:0}</style>"
		 "</head><body><iframe id='tm_frame'></iframe><script>"
		 "(function(){"
		 "var frame = document.getElementById('tm_frame');"
		 "window.__tmDoc = null; window.__tmReady = false; window.__tmClosed = false; window.__tmQueue = [];"
		 "function openDoc(){ try { var d = frame.contentDocument || (frame.contentWindow && frame.contentWindow.document); if(!d) return false; window.__tmDoc = d; d.open(); window.__tmReady = true; var q = window.__tmQueue; window.__tmQueue = []; for(var i = 0; i < q.length; ++i) d.write(q[i]); if(window.__tmClosed) d.close(); return true; } catch(e){ return false; } }"
		 "window.__tmWrite = function(text){ if(!window.__tmReady){ window.__tmQueue.push(text); openDoc(); return window.__tmReady ? window.__tmDoc.readyState : 'queued'; } try { window.__tmDoc.write(text); return window.__tmDoc.readyState; } catch(e){ return 'ERR ' + e; } };"
		 "window.__tmClose = function(){ window.__tmClosed = true; if(!window.__tmReady){ openDoc(); return window.__tmReady ? true : 'queued'; } try { window.__tmDoc.close(); return true; } catch(e){ return 'ERR ' + e; } };"
		 "window.__tmRestoreScroll = function(y){ try { if(frame.contentWindow) frame.contentWindow.scrollTo(0, y); } catch(e){} };"
		 "if(!openDoc()) frame.addEventListener('load', openDoc);"
		 "frame.addEventListener('load', function(){ try { if(frame.contentDocument && frame.contentDocument.title) document.title = frame.contentDocument.title; } catch(e){} });"
		 "})();"
		 "</script></body></html>",
		flag ? @"true" : @"false", disableFlag ? @"true" : @"false"];
}

- (void)loadRequest:(NSURLRequest*)aRequest environment:(std::map<std::string, std::string> const&)anEnvironment autoScrolls:(BOOL)flag
{
	self.environment = anEnvironment;
	self.commandIdentifier = [NSURLProtocol propertyForKey:@"commandIdentifier" inRequest:aRequest];
	self.command           = [NSURLProtocol propertyForKey:@"command" inRequest:aRequest];
	self.processName       = [NSURLProtocol propertyForKey:@"processName" inRequest:aRequest];
	self.outputFileHandle  = [NSURLProtocol propertyForKey:@"fileHandle" inRequest:aRequest];
	self.outputProcessIdentifier = [[NSURLProtocol propertyForKey:@"processIdentifier" inRequest:aRequest] intValue];
	self.autoScrolls       = flag;

	_htmlBuffer.clear();
	[self.pendingHTML setString:@""];
	self.wrapperReady = NO;
	self.streamClosed = NO;
	self.streamCloseSent = NO;
	self.streamCancelled = NO;
	self.pendingScrollY = 0;
	self.lastScrollY = 0;

	self.runningCommand = self.commandIdentifier != nil;
	self.usingWrapper   = self.outputFileHandle != nil;
	self.bridge.acceptsMessages = !self.disableJavaScriptAPI;

	[self willChangeValueForKey:@"mainFrameTitle"];
	if(self.usingWrapper)
	{
		[self.webView loadHTMLString:[self wrapperHTMLWithAutoScroll:flag disableJavaScriptAPI:self.disableJavaScriptAPI] baseURL:[NSURL fileURLWithPath:@"/" isDirectory:YES]];
		[self startReadingOutputStream];
	}
	else
	{
		[self.webView loadRequest:aRequest];
	}
	[self didChangeValueForKey:@"mainFrameTitle"];
}

- (void)startReadingOutputStream
{
	NSFileHandle* fh = self.outputFileHandle;
	if(!fh)
	{
		self.outputFileHandle = nil;
		[self finishOutputStream];
		return;
	}

	int fd = fh.fileDescriptor;
	__weak OakHTMLOutputView* weakSelf = self;
	dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
		char buf[8192];
		ssize_t len = 0;
		while((len = read(fd, buf, sizeof(buf))) > 0)
		{
			NSData* data = [NSData dataWithBytes:buf length:len];
			dispatch_sync(dispatch_get_main_queue(), ^{
				OakHTMLOutputView* strongSelf = weakSelf;
				if(strongSelf && !strongSelf.streamCancelled)
					[strongSelf appendHTMLData:data];
			});
		}
		if(len == -1)
			perror("HTMLOutput: read");
		[fh closeFile];
		dispatch_sync(dispatch_get_main_queue(), ^{
			OakHTMLOutputView* strongSelf = weakSelf;
			if(strongSelf)
				[strongSelf finishOutputStream];
		});
	});
}

- (void)appendHTMLData:(NSData*)data
{
	if(!data.length)
		return;
	char const* bytes = (char const*)data.bytes;
	auto range = add_bytes_to_utf8_buffer(_htmlBuffer, bytes, bytes + data.length, false);
	if(range.first == range.second)
		return;
	NSString* text = [[NSString alloc] initWithBytes:&*range.first length:(NSUInteger)(range.second - range.first) encoding:NSUTF8StringEncoding];
	if(!text)
		return;

	if(!self.wrapperReady)
	{
		[self.pendingHTML appendString:text];
		return;
	}
	[self.bridge enqueueJavaScript:[NSString stringWithFormat:@"window.__tmWrite(%@);", JSStringLiteral(text)]];
}

- (void)finishOutputStream
{
	if(self.streamClosed)
		return;
	self.streamClosed = YES;
	if(self.wrapperReady)
		[self closeWrapper];
}

- (void)closeWrapper
{
	if(self.streamCloseSent)
		return;
	self.streamCloseSent = YES;
	[self.bridge enqueueJavaScript:@"window.__tmClose();"];
	self.runningCommand = NO;
	self.statusBar.busy = NO;
	self.statusBar.progress = 0;
	self.statusBar.canGoBack = self.webView.canGoBack;
	self.statusBar.canGoForward = self.webView.canGoForward;
}

- (void)cancelStream
{
	if(self.streamCancelled)
		return;
	self.streamCancelled = YES;
	if(self.outputProcessIdentifier > 0)
		oak::kill_process_group_in_background(self.outputProcessIdentifier);
	[self.webView stopLoading];
}

- (void)stopLoadingWithUserInteraction:(BOOL)askUserFlag completionHandler:(void(^)(BOOL didStop))handler
{
	id command = self.command;
	if(command)
	{
		NSAlert* alert = askUserFlag ? [NSAlert tmAlertWithMessageText:[NSString stringWithFormat:@"Stop “%@”?", self.processName ?: @""] informativeText:@"The job that the task is performing will not be completed." buttons:@"Stop", @"Cancel", nil] : nil;

		__weak __block id token = [NSNotificationCenter.defaultCenter addObserverForName:@"OakCommandDidTerminateNotification" object:command queue:nil usingBlock:^(NSNotification* notification){
			if(alert)
				[self.window endSheet:alert.window returnCode:NSAlertFirstButtonReturn];
			handler(YES);
			[NSNotificationCenter.defaultCenter removeObserver:token];
		}];

		if(alert)
		{
			[alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse returnCode){
				if(returnCode == NSAlertFirstButtonReturn) /* "Stop" */
				{
					[self cancelStream];
				}
				else
				{
					handler(NO);
					[NSNotificationCenter.defaultCenter removeObserver:token];
				}
			}];
		}
		else
		{
			[self cancelStream];
		}
	}
	else
	{
		[self cancelStream];
		handler(YES);
	}
}

- (void)setContent:(NSString*)someHTML
{
	self.pendingScrollY = self.lastScrollY;
	self.usingWrapper = NO;
	self.wrapperReady = NO;
	self.streamClosed = YES;
	self.runningCommand = NO;
	[self.webView loadHTMLString:someHTML baseURL:[NSURL fileURLWithPath:NSHomeDirectory() isDirectory:YES]];
}

- (NSString*)mainFrameTitle
{
	if(OakIsEmptyString(self.webView.title))
	{
		if(self.processName)
			return self.processName;
	}
	return self.webView.title ?: @"";
}

- (void)viewDidMoveToWindow
{
	[NSNotificationCenter.defaultCenter removeObserver:self name:NSWindowWillCloseNotification object:nil];
	if(self.window)
		[NSNotificationCenter.defaultCenter addObserver:self selector:@selector(windowWillClose:) name:NSWindowWillCloseNotification object:self.window];
	self.visible = self.window ? YES : NO;
}

- (void)windowWillClose:(NSNotification*)aNotification
{
	self.visible = NO;
}

// ==================
// = Navigation API =
// ==================

- (void)webView:(WKWebView*)sender didStartProvisionalNavigation:(WKNavigation*)navigation
{
	self.statusBar.busy = YES;
	[self setUpdatesProgress:!self.isRunningCommand];
}

- (void)webView:(WKWebView*)sender didFinishNavigation:(WKNavigation*)navigation
{
	if(self.usingWrapper)
	{
		if(!self.wrapperReady)
		{
			self.wrapperReady = YES;
			if(self.pendingHTML.length)
			{
				NSString* pending = [self.pendingHTML copy];
				[self.pendingHTML setString:@""];
				[self.bridge enqueueJavaScript:[NSString stringWithFormat:@"window.__tmWrite(%@);", JSStringLiteral(pending)]];
			}
			if(self.streamClosed)
				[self closeWrapper];
		}
		return;
	}

	self.runningCommand = NO;
	if(self.pendingScrollY > 0)
	{
		double y = self.pendingScrollY;
		self.pendingScrollY = 0;
		[self.bridge enqueueJavaScript:[NSString stringWithFormat:@"window.scrollTo(0, %g);", y]];
	}
	[super webView:sender didFinishNavigation:navigation];
}

- (void)webView:(WKWebView*)sender didFailProvisionalNavigation:(WKNavigation*)navigation withError:(NSError*)error
{
	self.runningCommand = NO;
	[super webView:sender didFailProvisionalNavigation:navigation withError:error];
}

- (void)webView:(WKWebView*)sender didFailNavigation:(WKNavigation*)navigation withError:(NSError*)error
{
	self.runningCommand = NO;
	[super webView:sender didFailNavigation:navigation withError:error];
}

// =========================================
// = Navigation policy : Intercept txmt:// =
// =========================================

- (void)webView:(WKWebView*)webView decidePolicyForNavigationAction:(WKNavigationAction*)navigationAction decisionHandler:(void(^)(WKNavigationActionPolicy))decisionHandler
{
	NSURL* url = navigationAction.request.URL;
	if([[url scheme] isEqualToString:@"txmt"])
	{
		auto projectUUID = _environment.find("TM_PROJECT_UUID");
		if(projectUUID != _environment.end())
			url = [NSURL URLWithString:[[url absoluteString] stringByAppendingFormat:@"&project=%@", [NSString stringWithCxxString:projectUUID->second]]];
		decisionHandler(WKNavigationActionPolicyCancel);
		[NSApp sendAction:@selector(handleTxMtURL:) to:nil from:url];
		return;
	}
	[super webView:webView decidePolicyForNavigationAction:navigationAction decisionHandler:decisionHandler];
}

// ====================
// = Printing Support =
// ====================

- (IBAction)printDocument:(id)sender
{
	NSPrintInfo* info = [NSPrintInfo.sharedPrintInfo copy];
	NSRect display = NSIntersectionRect(info.imageablePageBounds, (NSRect){ NSZeroPoint, info.paperSize });
	info.leftMargin   = NSMinX(display);
	info.rightMargin  = info.paperSize.width - NSMaxX(display);
	info.topMargin    = info.paperSize.height - NSMaxY(display);
	info.bottomMargin = NSMinY(display);

	NSPrintOperation* printer = [self.webView printOperationWithPrintInfo:info];
	[[printer printPanel] setOptions:[[printer printPanel] options] | NSPrintPanelShowsPaperSize | NSPrintPanelShowsOrientation];
	[printer runOperationModalForWindow:self.window delegate:nil didRunSelector:NULL contextInfo:nil];
}
@end
