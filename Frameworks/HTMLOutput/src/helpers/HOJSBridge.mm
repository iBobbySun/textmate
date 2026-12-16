#import "HOJSBridge.h"
#import "add_to_buffer.h"
#import <Foundation/Foundation.h>
#import <OakFoundation/NSString Additions.h>
#import <oak/debug.h>
#import <OakAppKit/NSAlert Additions.h>
#import <document/OakDocument.h>
#import <document/OakDocumentController.h>
#import <text/utf8.h>
#import <ns/ns.h>
#import <cf/run_loop.h>
#import <io/exec.h>
#import <os/log.h>

static NSString* JSStringLiteral (NSString* str)
{
	NSData* data = [NSJSONSerialization dataWithJSONObject:@[ str ?: @"" ] options:0 error:nil];
	NSString* json = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"[\"\"]";
	NSString* res = [json substringWithRange:NSMakeRange(1, json.length - 2)];
	res = [res stringByReplacingOccurrencesOfString:[NSString stringWithFormat:@"%C", (unichar)0x2028] withString:@"\\u2028"];
	res = [res stringByReplacingOccurrencesOfString:[NSString stringWithFormat:@"%C", (unichar)0x2029] withString:@"\\u2029"];
	return res;
}

@interface HOJSShellCommand : NSObject
@property (nonatomic, readonly) NSInteger identifier;
@property (nonatomic, weak) HOJSBridge* bridge;
@property (nonatomic) BOOL synchronous;
@property (nonatomic) int status;
@property (nonatomic) NSString* commandText;

- (instancetype)initWithCommand:(NSString*)aCommand environment:(const std::map<std::string, std::string>&)someEnvironment identifier:(NSInteger)anIdentifier bridge:(HOJSBridge*)aBridge;
- (instancetype)initWithSynchronousCommand:(NSString*)aCommand environment:(const std::map<std::string, std::string>&)someEnvironment;
- (NSDictionary*)runSynchronously;
- (void)writeToInput:(NSString*)someData;
- (void)closeInput;
- (void)cancelCommand;
@end

@interface HOJSShellCommand ()
{
	io::process_t _process;
	std::string _output, _error;
	std::shared_ptr<cf::run_loop_t> _runLoop;
}
@property (nonatomic, readwrite) NSInteger identifier;
@end

@implementation HOJSShellCommand
- (instancetype)initWithCommand:(NSString*)aCommand environment:(const std::map<std::string, std::string>&)someEnvironment identifier:(NSInteger)anIdentifier bridge:(HOJSBridge*)aBridge
{
	if(self = [super init])
	{
		self.identifier = anIdentifier;
		self.bridge = aBridge;
		self.commandText = aCommand;
		_process = io::spawn(std::vector<std::string>{ "/bin/sh", "-c", to_s(aCommand) }, someEnvironment);
		if(_process)
		{
			dispatch_group_t group = dispatch_group_create();
			dispatch_queue_t queue = dispatch_get_main_queue();
			[self exhaustFileDescriptor:_process.out inQueue:queue group:group isError:NO];
			[self exhaustFileDescriptor:_process.err inQueue:queue group:group isError:YES];

			dispatch_group_async(group, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
				int result = 0;
				if(waitpid(_process.pid, &result, 0) != _process.pid)
					perror("HOJSShellCommand: waitpid");
				_process.pid = -1;
				dispatch_sync(queue, ^{
					self.status = WIFEXITED(result) ? WEXITSTATUS(result) : -1;
				});
			});

			__weak HOJSShellCommand* weakSelf = self;
			dispatch_group_notify(group, dispatch_get_main_queue(), ^{
				HOJSShellCommand* strongSelf = weakSelf;
				if(!strongSelf)
					return;
				[strongSelf closeAllDescriptors];
				[strongSelf.bridge dispatchFrameEvent:@"exit" commandIdentifier:strongSelf.identifier payload:@{ @"status": @(strongSelf.status) }];
				[strongSelf.bridge shellCommandDidExit:strongSelf];
			});
		}
		else
		{
			__weak HOJSShellCommand* weakSelf = self;
			dispatch_async(dispatch_get_main_queue(), ^{
				HOJSShellCommand* strongSelf = weakSelf;
				if(!strongSelf)
					return;
				[strongSelf.bridge dispatchFrameEvent:@"exit" commandIdentifier:strongSelf.identifier payload:@{ @"status": @(-1) }];
				[strongSelf.bridge shellCommandDidExit:strongSelf];
			});
		}
	}
	return self;
}

- (instancetype)initWithSynchronousCommand:(NSString*)aCommand environment:(const std::map<std::string, std::string>&)someEnvironment
{
	if(self = [super init])
	{
		self.synchronous = YES;
		self.commandText = aCommand;
		_process = io::spawn(std::vector<std::string>{ "/bin/sh", "-c", to_s(aCommand) }, someEnvironment);
		if(_process)
		{
			_runLoop = std::make_shared<cf::run_loop_t>(kCFRunLoopDefaultMode, 15);
			auto weakRunLoop = std::weak_ptr<cf::run_loop_t>(_runLoop);
			dispatch_group_t group = dispatch_group_create();
			dispatch_queue_t queue = dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0);
			[self exhaustFileDescriptor:_process.out inQueue:queue group:group isError:NO];
			[self exhaustFileDescriptor:_process.err inQueue:queue group:group isError:YES];

			dispatch_group_async(group, queue, ^{
				int result = 0;
				if(waitpid(_process.pid, &result, 0) != _process.pid)
					perror("HOJSShellCommand: waitpid");
				_process.pid = -1;
				self.status = WIFEXITED(result) ? WEXITSTATUS(result) : -1;
			});

			dispatch_group_notify(group, dispatch_get_main_queue(), ^{
				if(_process.out != -1)
				{
					close(_process.out);
					_process.out = -1;
				}
				if(_process.err != -1)
				{
					close(_process.err);
					_process.err = -1;
				}
				if(auto runLoop = weakRunLoop.lock())
					runLoop->stop();
			});
			[self closeInput];
		}
	}
	return self;
}

- (void)exhaustFileDescriptor:(int)fd inQueue:(dispatch_queue_t)queue group:(dispatch_group_t)group isError:(BOOL)isError
{
	dispatch_group_async(group, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
		char tmp[1024];
		char* bytes = tmp;
		while(ssize_t len = read(fd, &tmp[0], sizeof(tmp)))
		{
			if(len < 0)
				break;

			dispatch_sync(queue, ^{
				std::string& buf = isError ? _error : _output;
				auto range = add_bytes_to_utf8_buffer(buf, bytes, bytes + len, false);
				if(!self.synchronous && range.first != range.second)
				{
					NSString* text = [[NSString alloc] initWithBytes:&*range.first length:(NSUInteger)(range.second - range.first) encoding:NSUTF8StringEncoding];
					if(text)
						[self.bridge dispatchFrameEvent:isError ? @"error" : @"output" commandIdentifier:self.identifier payload:@{ @"text": text }];
				}
			});
		}
	});
}

- (void)closeAllDescriptors
{
	if(_process.out != -1)
	{
		close(_process.out);
		_process.out = -1;
	}
	if(_process.err != -1)
	{
		close(_process.err);
		_process.err = -1;
	}
	[self closeInput];
}

- (NSString*)stringFromBuffer:(std::string const&)buf
{
	if(buf.empty())
		return @"";
	auto to = utf8::find_safe_end(buf.begin(), buf.end());
	return [[NSString alloc] initWithBytes:buf.data() length:(NSUInteger)(to - buf.begin()) encoding:NSUTF8StringEncoding] ?: @"";
}

- (NSDictionary*)runSynchronously
{
	if(!_process)
		return @{ @"outputString": @"", @"errorString": @"", @"status": @(-1) };

	while(_runLoop->start() == false)
	{
		NSAlert* alert = [[NSAlert alloc] init];
		alert.messageText     = @"JavaScript Warning";
		alert.informativeText = [NSString stringWithFormat:@"The command ‘%@’ has been running for 15 seconds. Would you like to stop it?\n\nTo avoid this warning, the bundle command should use the asynchronous version of TextMate.system().", self.commandText ?: @""];
		[alert addButtons:@"Stop Command", @"Cancel", nil];
		if([alert runModal] == NSAlertFirstButtonReturn)
		{
			_runLoop.reset();
			[self cancelCommand];
			break;
		}
	}

	return @{
		@"outputString": [self stringFromBuffer:_output],
		@"errorString":  [self stringFromBuffer:_error],
		@"status":       @(self.status),
	};
}

- (void)writeToInput:(NSString*)someData
{
	if(_process.in != -1)
	{
		char const* bytes = [someData UTF8String];
		if(bytes)
			write(_process.in, bytes, strlen(bytes));
	}
}

- (void)closeInput
{
	if(_process.in != -1)
	{
		close(_process.in);
		_process.in = -1;
	}
}

- (void)cancelCommand
{
	[self closeInput];
	if(_process.pid != -1)
		kill(_process.pid, SIGINT);
}

- (void)dealloc
{
	[self closeInput];
	if(_process.pid != -1)
		kill(_process.pid, SIGINT);
}
@end

// ====================
// = JavaScript Bridge =
// ====================

static char const* const kBridgeScriptUTF8 = R"JS(
(function(){
  if(window.__tmBridgeInstalled) return;
  window.__tmBridgeInstalled = true;
  var isTop = (window === window.top);
  var disabled = false;
  try {
    if(isTop) disabled = (window.__tmDisableJavascriptAPI === true);
    else disabled = (window.parent && window.parent.__tmDisableJavascriptAPI === true);
  } catch(e){}
  if(disabled) return;
  function post(msg){ try { if(window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.textMate) window.webkit.messageHandlers.textMate.postMessage(msg); } catch(e){} }
  function contentWindow(){ if(isTop){ try { var f = document.getElementById('tm_frame'); if(f && f.contentWindow) return f.contentWindow; } catch(e){} } return window; }
  window.__tmFrameDispatch = function(id, event, payloadJSON){
    try {
      var payload = payloadJSON ? JSON.parse(payloadJSON) : {};
      var w = contentWindow();
      if(w && w.__textmateDispatch)
        w.__textmateDispatch(id, event, payload);
    } catch(e){}
  };
  window.__tmContentWindow = function(){ return contentWindow(); };

  if(!isTop)
  {
    try {
      window.addEventListener('scroll', function(){
        var y = window.scrollY || (document.documentElement ? document.documentElement.scrollTop : 0) || 0;
        if(typeof window.__tmLastScroll !== 'number' || Math.abs(window.__tmLastScroll - y) >= 1)
        {
          window.__tmLastScroll = y;
          post({type:'scroll', y:y});
        }
      }, {passive:true});
      function reportTitle(){
        try {
          if(window.parent && window.parent !== window)
            window.parent.document.title = document.title || '';
        } catch(e){}
      }
      document.addEventListener('DOMContentLoaded', reportTitle);
      window.addEventListener('load', reportTitle);
      new MutationObserver(reportTitle).observe(document, {subtree:true, childList:true, characterData:true});
    } catch(e){}
  }
  else
  {
    try {
      window.addEventListener('scroll', function(){ post({type:'scroll', y: window.scrollY || 0}); }, {passive:true});
    } catch(e){}
  }

  if(!isTop)
  {
    try {
      if(window.parent && window.parent.__tmAutoScroll === true)
      {
        var atBottom = true;
        window.addEventListener('scroll', function(){
          var doc = document.documentElement;
          atBottom = (window.innerHeight + window.scrollY) >= ((doc ? doc.scrollHeight : 0) - 24);
        }, {passive:true});
        var scroller = function(){
          if(atBottom)
          {
            try {
              var h = Math.max(document.documentElement ? document.documentElement.scrollHeight : 0, document.body ? document.body.scrollHeight : 0);
              window.scrollTo(0, h);
            } catch(e){}
          }
        };
        new MutationObserver(scroller).observe(document, {childList:true, subtree:true, characterData:true, attributes:true});
      }
    } catch(e){}
  }

  function linkFor(e){
    var t = e.target;
    while(t && t !== document)
    {
      if(t.tagName === 'A' && t.href)
        return t.href;
      t = t.parentNode;
    }
    return '';
  }
  document.addEventListener('mouseover', function(e){ post({type:'status', text:linkFor(e) || ''}); }, true);
  document.addEventListener('mouseout', function(e){ post({type:'status', text:''}); }, true);

  try {
    var oldError = console.error;
    console.error = function(){
      try { post({type:'log', message: Array.prototype.map.call(arguments, String).join(' ')}); } catch(e){}
      return oldError.apply(console, arguments);
    };
  } catch(e){}

  var nextId = 1;
  var commands = {};
  function ShellCommand(id){
    this.__id = id;
    this.outputString = '';
    this.errorString = '';
    this.status = 0;
    this.__handler = null;
    var outHandler = null, errHandler = null;
    Object.defineProperty(this, 'onreadoutput', {
      enumerable: true,
      get: function(){ return outHandler; },
      set: function(fn){
        outHandler = (typeof fn === 'function') ? fn : null;
        if(outHandler){ try { outHandler.call(this, this.outputString); } catch(e){} }
      }
    });
    Object.defineProperty(this, 'onreaderror', {
      enumerable: true,
      get: function(){ return errHandler; },
      set: function(fn){
        errHandler = (typeof fn === 'function') ? fn : null;
        if(errHandler){ try { errHandler.call(this, this.errorString); } catch(e){} }
      }
    });
  }
  ShellCommand.prototype.cancel = function(){ post({type:'system.cancel', id:this.__id}); };
  ShellCommand.prototype.write = function(s){ post({type:'system.write', id:this.__id, data:String(s)}); };
  ShellCommand.prototype.close = function(){ post({type:'system.close', id:this.__id}); };

  window.__textmateDispatch = function(id, event, payload){
    var cmd = commands[id];
    if(!cmd) return;
    if(event === 'output')
    {
      var out = payload.text || '';
      cmd.outputString += out;
      if(typeof cmd.onreadoutput === 'function') { try { cmd.onreadoutput.call(cmd, out); } catch(e){} }
    }
    else if(event === 'error')
    {
      var err = payload.text || '';
      cmd.errorString += err;
      if(typeof cmd.onreaderror === 'function') { try { cmd.onreaderror.call(cmd, err); } catch(e){} }
    }
    else if(event === 'exit')
    {
      cmd.status = payload.status | 0;
      delete commands[id];
      var handler = cmd.__handler;
      cmd.__handler = null;
      if(typeof handler === 'function') { try { handler.call(handler, cmd); } catch(e){} }
    }
  };

  var obj = {
    system: function(command, handler){
      if(handler === undefined || handler === null)
      {
        var response = null;
        try { response = window.prompt('__textmate_sync_system__', String(command)); } catch(e){}
        try {
          var r = JSON.parse(response || '{}');
          return { outputString: r.outputString || '', errorString: r.errorString || '', status: (r.status === undefined ? -1 : r.status) };
        } catch(e){
          return { outputString: '', errorString: '', status: -1 };
        }
      }
      var id = nextId++;
      var cmd = new ShellCommand(id);
      cmd.__handler = handler;
      commands[id] = cmd;
      post({type:'system', id:id, command:String(command)});
      return cmd;
    },
    log: function(msg){ post({type:'log', message:String(msg)}); },
    open: function(path, options){ post({type:'open', path:String(path), options: (options === undefined ? null : options)}); }
  };
  var busy = false, progress = 0;
  Object.defineProperty(obj, 'busy', { enumerable:true, get:function(){ return busy; }, set:function(v){ busy = !!v; post({type:'busy', value:busy}); } });
  Object.defineProperty(obj, 'isBusy', { enumerable:true, get:function(){ return busy; }, set:function(v){ obj.busy = v; } });
  Object.defineProperty(obj, 'progress', { enumerable:true, get:function(){ return progress; }, set:function(v){ progress = Number(v) || 0; post({type:'progress', value:progress}); } });
  try { Object.defineProperty(window, 'TextMate', { value: obj, configurable: true, enumerable: true }); } catch(e){ window.TextMate = obj; }
})();
)JS";

@implementation HOJSBridge
{
	std::map<std::string, std::string> _environment;
	NSMutableDictionary<NSNumber*, HOJSShellCommand*>* _commands;
	NSMutableArray<NSString*>* _scriptQueue;
	BOOL _scriptBusy;
}

- (instancetype)initWithWebView:(WKWebView*)aWebView
{
	if(self = [super init])
	{
		_webView        = aWebView;
		_commands       = [NSMutableDictionary dictionary];
		_scriptQueue    = [NSMutableArray array];
		_acceptsMessages = YES;
	}
	return self;
}

+ (NSString*)userScriptSource
{
	return [NSString stringWithUTF8String:kBridgeScriptUTF8];
}

- (std::map<std::string, std::string> const&)environment
{
	return _environment;
}

- (void)setEnvironment:(const std::map<std::string, std::string>&)variables
{
	_environment = variables;
}

- (void)enqueueJavaScript:(NSString*)script
{
	if(![NSThread isMainThread])
	{
		dispatch_async(dispatch_get_main_queue(), ^{ [self enqueueJavaScript:script]; });
		return;
	}
	if(!script.length)
		return;
	[_scriptQueue addObject:script];
	[self drainJavaScriptQueue];
}

- (void)drainJavaScriptQueue
{
	if(_scriptBusy || _scriptQueue.count == 0)
		return;
	WKWebView* webView = self.webView;
	if(!webView)
	{
		[_scriptQueue removeAllObjects];
		return;
	}
	_scriptBusy = YES;
	NSString* script = _scriptQueue.firstObject;
	[_scriptQueue removeObjectAtIndex:0];
	__weak HOJSBridge* weakSelf = self;
	[webView evaluateJavaScript:script completionHandler:^(id result, NSError* error){
		dispatch_async(dispatch_get_main_queue(), ^{
			HOJSBridge* strongSelf = weakSelf;
			if(!strongSelf)
				return;
			if(error)
				os_log_error(OS_LOG_DEFAULT, "JS error: %{public}@", error.localizedDescription);
			strongSelf->_scriptBusy = NO;
			[strongSelf drainJavaScriptQueue];
		});
	}];
}

- (void)dispatchFrameEvent:(NSString*)event commandIdentifier:(NSInteger)identifier payload:(NSDictionary*)payload
{
	NSData* data = [NSJSONSerialization dataWithJSONObject:payload ?: @{} options:0 error:nil];
	NSString* json = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"{}";
	NSString* script = [NSString stringWithFormat:@"window.__tmFrameDispatch(%ld, %@, %@);", (long)identifier, JSStringLiteral(event), JSStringLiteral(json)];
	[self enqueueJavaScript:script];
}

- (void)shellCommandDidExit:(HOJSShellCommand*)aCommand
{
	[_commands removeObjectForKey:@(aCommand.identifier)];
}

- (void)openFile:(NSString*)path withOptions:(id)options
{
	text::range_t range = text::range_t::undefined;
	if([options isKindOfClass:[NSNumber class]])
		range = text::pos_t([options intValue]-1, 0);
	else if([options isKindOfClass:[NSString class]])
		range = to_s(options);
	if(OakDocument* doc = [OakDocumentController.sharedInstance documentWithPath:path])
		[OakDocumentController.sharedInstance showDocument:doc andSelect:range inProject:nil bringToFront:YES];
}

- (NSDictionary*)runSynchronousSystemCommand:(NSString*)aCommand
{
	HOJSShellCommand* command = [[HOJSShellCommand alloc] initWithSynchronousCommand:aCommand environment:self.environment];
	return [command runSynchronously];
}

- (void)userContentController:(WKUserContentController*)userContentController didReceiveScriptMessage:(WKScriptMessage*)message
{
	if(!_acceptsMessages || ![message.body isKindOfClass:[NSDictionary class]])
		return;
	WKSecurityOrigin* origin = message.frameInfo.securityOrigin;
	NSString* protocol = origin.protocol.lowercaseString;
	if(protocol.length && ![protocol isEqualToString:@"file"] && ![protocol isEqualToString:@"about"])
		return;
	NSDictionary* body = message.body;
	NSString* type = body[@"type"];
	if([type isEqualToString:@"system"])
	{
		NSInteger identifier = [body[@"id"] integerValue];
		NSString* command = [body[@"command"] description] ?: @"";
		[_commands[@(identifier)] cancelCommand];
		_commands[@(identifier)] = [[HOJSShellCommand alloc] initWithCommand:command environment:self.environment identifier:identifier bridge:self];
	}
	else if([type isEqualToString:@"system.write"])
	{
		[_commands[@([body[@"id"] integerValue])] writeToInput:body[@"data"] ?: @""];
	}
	else if([type isEqualToString:@"system.close"])
	{
		[_commands[@([body[@"id"] integerValue])] closeInput];
	}
	else if([type isEqualToString:@"system.cancel"])
	{
		[_commands[@([body[@"id"] integerValue])] cancelCommand];
	}
	else if([type isEqualToString:@"log"])
	{
		os_log_info(OS_LOG_DEFAULT, "JavaScript Log: %{public}@", [body[@"message"] description] ?: @"");
	}
	else if([type isEqualToString:@"open"])
	{
		[self openFile:[body[@"path"] description] withOptions:body[@"options"]];
	}
	else if([type isEqualToString:@"busy"])
	{
		self.delegate.busy = [body[@"value"] boolValue];
	}
	else if([type isEqualToString:@"progress"])
	{
		self.delegate.progress = [body[@"value"] doubleValue];
	}
	else if([type isEqualToString:@"status"])
	{
		self.delegate.statusText = [body[@"text"] description] ?: @"";
	}
	else if([type isEqualToString:@"scroll"])
	{
		if(self.scrollHandler)
			self.scrollHandler([body[@"y"] doubleValue]);
	}
}
@end
