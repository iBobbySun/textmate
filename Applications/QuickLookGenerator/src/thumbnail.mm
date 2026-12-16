#import "ql_shared.h"
#import <Cocoa/Cocoa.h>
#import <QuickLookThumbnailing/QuickLookThumbnailing.h>

@interface TextMateQLThumbnailProvider : QLThumbnailProvider
@end

@implementation TextMateQLThumbnailProvider
- (void)provideThumbnailForFileRequest:(QLFileThumbnailRequest*)request completionHandler:(void(^)(QLThumbnailReply* reply, NSError* error))handler
{
	NSURL* url = request.fileURL;
	CGSize maxSize = request.maximumSize;
	if(maxSize.width <= 0 || maxSize.height <= 0)
		maxSize = CGSizeMake(512, 512);

	dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
		@autoreleasepool {
			NSAttributedString* output = QLCreateThumbnailString(url);
			QLThumbnailReply* reply = nil;
			if(output)
			{
				reply = [QLThumbnailReply replyWithContextSize:maxSize drawingBlock:^BOOL(CGContextRef context){
					@autoreleasepool {
						NSGraphicsContext* graphicsContext = [NSGraphicsContext graphicsContextWithCGContext:context flipped:YES];
						if(!graphicsContext)
							return NO;
						[NSGraphicsContext saveGraphicsState];
						[NSGraphicsContext setCurrentContext:graphicsContext];
						CGContextSaveGState(context);
						CGContextTranslateCTM(context, 0.0, maxSize.height);
						CGContextScaleCTM(context, 1.0, -1.0);
						[output drawAtPoint:NSZeroPoint];
						CGContextRestoreGState(context);
						[NSGraphicsContext restoreGraphicsState];
						return YES;
					}
				}];
			}

			dispatch_async(dispatch_get_main_queue(), ^{
				if(reply)
					handler(reply, nil);
				else
					handler(nil, [NSError errorWithDomain:@"com.macromates.TextMate.QuickLook" code:1 userInfo:@{ NSLocalizedDescriptionKey: @"Unable to create thumbnail." }]);
			});
		}
	});
}
@end
