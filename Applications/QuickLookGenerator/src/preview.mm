#import "ql_shared.h"
#import <Cocoa/Cocoa.h>
#import <QuickLookUI/QuickLookUI.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@interface TextMateQLPreviewProvider : QLPreviewProvider <QLPreviewingController>
@end

@implementation TextMateQLPreviewProvider
- (void)providePreviewForFileRequest:(QLFilePreviewRequest*)request completionHandler:(void(^)(QLPreviewReply* reply, NSError* error))handler
{
	NSURL* url = request.fileURL;
	dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
		@autoreleasepool {
			NSColor* backgroundColor = nil;
			NSAttributedString* output = QLCreatePreviewString(url, &backgroundColor);
			NSData* rtfData = nil;
			if(output.length)
			{
				rtfData = [output RTFFromRange:NSMakeRange(0, output.length) documentAttributes:@{
					NSDocumentTypeDocumentAttribute:    NSRTFTextDocumentType,
					NSBackgroundColorDocumentAttribute: backgroundColor ?: NSColor.whiteColor,
				}];
			}

			QLPreviewReply* reply = nil;
			if(rtfData.length)
			{
				NSData* data = [rtfData copy];
				UTType* type = [UTType typeWithIdentifier:@"public.rtf"] ?: UTTypeRTF;
				reply = [[QLPreviewReply alloc] initWithDataOfContentType:type contentSize:NSMakeSize(800, 600) dataCreationBlock:^NSData*(QLPreviewReply* reply, NSError** error){ return data; }];
			}

			dispatch_async(dispatch_get_main_queue(), ^{
				if(reply)
					handler(reply, nil);
				else
					handler(nil, [NSError errorWithDomain:@"com.macromates.TextMate.QuickLook" code:1 userInfo:@{ NSLocalizedDescriptionKey: @"Unable to create preview." }]);
			});
		}
	});
}
@end
