#import <oak/webkit.h>
#import <OakAppKit/OakPasteboard.h>
#import <OakFoundation/OakFoundation.h>
#import <OakFoundation/OakFindProtocol.h>
#import <OakFoundation/NSString Additions.h>
#import <document/OakDocument.h>
#import <document/OakDocumentController.h>
#import <ns/ns.h>

static NSString* JSStringLiteral (NSString* str)
{
	NSData* data = [NSJSONSerialization dataWithJSONObject:@[ str ?: @"" ] options:0 error:nil];
	NSString* json = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"[\"\"]";
	return [json substringWithRange:NSMakeRange(1, json.length - 2)];
}

static void EvaluateInContentFrame (WKWebView* webView, NSString* expression, void(^completion)(id result))
{
	NSString* script = [NSString stringWithFormat:@"(function(){ try { var w = (window.__tmContentWindow ? window.__tmContentWindow() : window); return (%@); } catch(e){ return null; } })()", expression];
	[webView evaluateJavaScript:script completionHandler:^(id result, NSError* error){
		if(completion)
			completion(error ? nil : result);
	}];
}

static void GetSelection (WKWebView* webView, void(^completion)(NSString* str))
{
	EvaluateInContentFrame(webView, @"(w.getSelection ? w.getSelection().toString() : '')", ^(id result){
		NSString* str = [result isKindOfClass:[NSString class]] ? result : nil;
		completion(str.length ? str : nil);
	});
}

static void PerformFind (WKWebView* webView, NSString* findString, BOOL ignoreCase, BOOL backwards, BOOL wrapAround, void(^completion)(BOOL found, NSString* selection))
{
	NSString* expression = [NSString stringWithFormat:@"w.find(%@, %@, %@, %@, false, false)", JSStringLiteral(findString ?: @""), ignoreCase ? @"false" : @"true", backwards ? @"true" : @"false", wrapAround ? @"true" : @"false"];
	EvaluateInContentFrame(webView, expression, ^(id result){
		BOOL found = [result isKindOfClass:[NSNumber class]] && [result boolValue];
		if(found)
			GetSelection(webView, ^(NSString* selection){ completion(YES, selection); });
		else
			completion(NO, nil);
	});
}

@interface WKWebView (OakFindNextPrevious)
- (IBAction)findNext:(id)sender;
- (IBAction)findPrevious:(id)sender;
- (IBAction)copySelectionToFindPboard:(id)sender;
- (IBAction)copySelectionToReplacePboard:(id)sender;
- (void)performFindOperation:(id <OakFindServerProtocol>)aFindServer;
@end

@implementation WKWebView (OakFindNextPrevious)
- (IBAction)copySelectionToFindPboard:(id)sender
{
	GetSelection(self, ^(NSString* str){
		if(str)
			[OakPasteboard.findPasteboard addEntryWithString:str];
		else
			NSBeep();
	});
}

- (IBAction)copySelectionToReplacePboard:(id)sender
{
	GetSelection(self, ^(NSString* str){
		if(str)
			[OakPasteboard.replacePasteboard addEntryWithString:str];
		else
			NSBeep();
	});
}

- (void)performFindOperation:(id <OakFindServerProtocol>)aFindServer
{
	if(aFindServer.findOperation == kFindOperationFind || aFindServer.findOperation == kFindOperationFindInSelection)
	{
		BOOL backwards  = aFindServer.findOptions & find::backwards;
		BOOL ignoreCase = aFindServer.findOptions & find::ignore_case;
		BOOL wrapAround = aFindServer.findOptions & find::wrap_around;
		PerformFind(self, aFindServer.findString, ignoreCase, backwards, wrapAround, ^(BOOL found, NSString* selection){
			if(found)
				[aFindServer didFind:1 occurrencesOf:selection atPosition:text::pos_t::undefined wrapped:NO];
			else
				[aFindServer didFind:0 occurrencesOf:aFindServer.findString atPosition:text::pos_t::undefined wrapped:NO];
		});
	}
}

- (IBAction)findNext:(id)sender
{
	OakPasteboardEntry* entry = [OakPasteboard.findPasteboard current];
	if(OakNotEmptyString(entry.string))
		PerformFind(self, entry.string, [NSUserDefaults.standardUserDefaults boolForKey:kUserDefaultsFindIgnoreCase], NO, [NSUserDefaults.standardUserDefaults boolForKey:kUserDefaultsFindWrapAround], ^(BOOL found, NSString* selection){});
}

- (IBAction)findPrevious:(id)sender
{
	OakPasteboardEntry* entry = [OakPasteboard.findPasteboard current];
	if(OakNotEmptyString(entry.string))
		PerformFind(self, entry.string, [NSUserDefaults.standardUserDefaults boolForKey:kUserDefaultsFindIgnoreCase], YES, [NSUserDefaults.standardUserDefaults boolForKey:kUserDefaultsFindWrapAround], ^(BOOL found, NSString* selection){});
}

- (void)viewSource:(id)sender
{
	EvaluateInContentFrame(self, @"(w.document && w.document.documentElement ? w.document.documentElement.outerHTML : '')", ^(id result){
		if(![result isKindOfClass:[NSString class]])
			return;
		// The source can be large; strip the outer <html> wrapper added by serialization is not necessary, keep as-is.
		NSString* str = result;
		NSString* name = OakNotEmptyString(self.title) ? self.title : nil;
		OakDocument* doc = [OakDocument documentWithString:str fileType:@"text.html.basic" customName:name];
		[OakDocumentController.sharedInstance showDocument:doc inProject:nil bringToFront:YES];
	});
}
@end
