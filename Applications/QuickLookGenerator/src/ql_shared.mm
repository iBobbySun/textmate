#import "ql_shared.h"
#import <OSAKit/OSAKit.h>
#import <buffer/buffer.h>
#import <bundles/bundles.h>
#import <file/bytes.h>
#import <file/type.h>
#import <file/reader.h>
#import <io/path.h>
#import <ns/ns.h>
#import <oak/misc.h>
#import <plist/fs_cache.h>
#import <scope/scope.h>
#import <settings/settings.h>
#import <theme/theme.h>
#import <OakFoundation/NSString Additions.h>

static NSBundle* ContainingAppBundle ()
{
	NSURL* url = NSBundle.mainBundle.bundleURL;
	for(int i = 0; i < 4 && url; ++i)
	{
		if([[url pathExtension] isEqualToString:@"app"])
			return [NSBundle bundleWithURL:url];
		url = [url URLByDeletingLastPathComponent];
	}
	return nil;
}

static NSString* QuickLookCacheDirectory ()
{
	NSArray* dirs = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES);
	NSString* res = [(dirs.firstObject ?: NSTemporaryDirectory()) stringByAppendingPathComponent:@"com.macromates.TextMate.QuickLook"];
	[NSFileManager.defaultManager createDirectoryAtPath:res withIntermediateDirectories:YES attributes:nil error:nil];
	return res;
}

static BOOL ExtractDefaultBundles (NSString* archivePath, NSString* cacheDir)
{
	NSString* managedDir = [cacheDir stringByAppendingPathComponent:@"Managed"];
	NSString* bundlesDir = [managedDir stringByAppendingPathComponent:@"Bundles"];
	NSFileManager* fm = NSFileManager.defaultManager;
	if([fm fileExistsAtPath:bundlesDir])
		return YES;

	[fm removeItemAtPath:managedDir error:nil];

	NSTask* task = [NSTask new];
	task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/tar"];
	task.arguments = @[ @"-xjf", archivePath, @"-C", cacheDir ];
	NSError* error = nil;
	if(![task launchAndReturnError:&error])
		return NO;
	[task waitUntilExit];
	return task.terminationStatus == 0 && [fm fileExistsAtPath:bundlesDir];
}

static BOOL gInitialized = NO;

static void Initialize ()
{
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		@autoreleasepool {
			NSBundle* appBundle = ContainingAppBundle();
			if(!appBundle)
				return;

			if(NSString* defaultSettings = [appBundle pathForResource:@"Default" ofType:@"tmProperties"])
				settings_t::set_default_settings_path(defaultSettings.fileSystemRepresentation);

			NSArray* appSupport = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES);
			NSString* globalSettings = [(appSupport.firstObject ?: NSTemporaryDirectory()) stringByAppendingPathComponent:@"TextMate/Global.tmProperties"];
			settings_t::set_global_settings_path(globalSettings.fileSystemRepresentation);

			NSString* archive = [appBundle pathForResource:@"DefaultBundles" ofType:@"tbz"];
			NSString* cacheDir = QuickLookCacheDirectory();
			if(!archive || !ExtractDefaultBundles(archive, cacheDir))
				return;

			std::string bundlesDir = path::join(to_s(cacheDir), "Managed/Bundles");
			std::string cacheFile  = path::join(to_s(cacheDir), "BundlesIndex.binary");

			plist::cache_t cache;
			cache.load_capnp(cacheFile);
			auto index = create_bundle_index({ bundlesDir }, cache);
			bundles::set_index(index.first, index.second);
			if(cache.dirty())
				cache.save_capnp(cacheFile);
			gInitialized = YES;
		}
	});
}

static std::string SetupBuffer (NSURL* url, ng::buffer_t& buffer, size_t maxSize = 20480, size_t maxLines = SIZE_T_MAX)
{
	std::string filePath = to_s(url.path ?: @"");
	std::string fileContents = NULL_STR;
	if(path::extension(filePath) == ".scpt")
	{
		@autoreleasepool {
			NSDictionary* err = nil;
			if(OSAScript* script = [[OSAScript alloc] initWithContentsOfURL:url error:&err])
			{
				fileContents = [[script source] UTF8String] ?: NULL_STR;
				std::replace(fileContents.begin(), fileContents.end(), '\r', '\n');
			}
		}
	}

	if(fileContents == NULL_STR)
		fileContents = file::read_utf8(filePath, nullptr, maxSize);

	if(maxLines != SIZE_T_MAX)
		fileContents.erase(std::find_if(fileContents.begin(), fileContents.end(), [&maxLines](char ch){ return ch == '\n' && --maxLines == 0; }), fileContents.end());

	buffer.insert(0, fileContents);

	std::string fileType = file::type(filePath, std::make_shared<io::bytes_t>(fileContents.data(), fileContents.size(), false));
	if(fileType != NULL_STR)
	{
		for(auto item : bundles::query(bundles::kFieldGrammarScope, fileType, scope::wildcard, bundles::kItemTypeGrammar))
		{
			buffer.set_grammar(item);
			break;
		}
	}
	return fileType;
}

static NSAttributedString* CreateAttributedString (ng::buffer_t& buffer, std::string const& themeUUID, std::string const& fontName, size_t fontSize, theme_ptr* themeOut = nullptr)
{
	if(themeUUID == NULL_STR || fontName == NULL_STR || fontSize == 0)
		return nil;

	bundles::item_ptr themeItem = bundles::lookup(themeUUID);
	if(!themeItem)
		return nil;

	theme_ptr theme = parse_theme(themeItem);
	if(!theme)
		return nil;

	theme = theme->copy_with_font_name_and_size(fontName, fontSize);
	if(themeOut)
		*themeOut = theme;

	buffer.wait_for_repair();
	std::map<size_t, scope::scope_t> scopes = buffer.scopes(0, buffer.size());

	NSMutableAttributedString* output = (__bridge_transfer NSMutableAttributedString*)CFAttributedStringCreateMutable(kCFAllocatorDefault, buffer.size());
	size_t from = 0;
	for(auto pair = scopes.begin(); pair != scopes.end(); )
	{
		styles_t styles = theme->styles_for_scope(pair->second);

		size_t to = ++pair != scopes.end() ? pair->first : buffer.size();

		[output appendAttributedString:[[NSAttributedString alloc] initWithString:[NSString stringWithCxxString:buffer.substr(from, to)] attributes:@{
			NSForegroundColorAttributeName:    [NSColor colorWithCGColor:styles.foreground()],
			NSBackgroundColorAttributeName:    [NSColor colorWithCGColor:styles.background()],
			NSFontAttributeName:               (__bridge NSFont*)styles.font(),
			NSUnderlineStyleAttributeName:     @(styles.underlined() ? NSUnderlineStyleSingle : NSUnderlineStyleNone),
			NSStrikethroughStyleAttributeName: @(styles.strikethrough() ? NSUnderlineStyleSingle : NSUnderlineStyleNone),
		}]];

		from = to;
	}
	return output;
}

static NSString* ThemeUUIDFallback (BOOL darkMode)
{
	char const* candidates[] = { darkMode ? kTwilightThemeUUID : kMacClassicThemeUUID, kMacClassicThemeUUID };
	for(char const* uuid : candidates)
	{
		if(bundles::lookup(uuid))
			return @(uuid);
	}
	return nil;
}

static BOOL CurrentDarkMode ()
{
	NSUserDefaults* defaults = [[NSUserDefaults alloc] initWithSuiteName:@"com.macromates.TextMate"];
	NSString* appearance = [defaults stringForKey:@"themeAppearance"];
	if([appearance isEqualToString:@"dark"])
		return YES;
	if([appearance isEqualToString:@"light"])
		return NO;

	NSAppearance* appAppearance = NSAppearance.currentAppearance;
	if(appAppearance)
	{
		NSAppearanceName name = [appAppearance bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]];
		return [name isEqualToString:NSAppearanceNameDarkAqua];
	}
	return NO;
}

static NSAttributedString* PlainTextAttributedString (ng::buffer_t& buffer, NSFont* font, NSColor* color, NSColor* background)
{
	std::string const text = buffer.substr(0, buffer.size());
	NSString* str = [[NSString alloc] initWithBytes:text.data() length:text.size() encoding:NSUTF8StringEncoding] ?: @"";
	return [[NSAttributedString alloc] initWithString:str attributes:@{
		NSFontAttributeName: font ?: [NSFont userFixedPitchFontOfSize:12],
		NSForegroundColorAttributeName: color ?: NSColor.textColor,
		NSBackgroundColorAttributeName: background ?: NSColor.textBackgroundColor,
	}];
}

NSAttributedString* QLCreatePreviewString (NSURL* url, NSColor** outBackgroundColor)
{
	Initialize();
	ng::buffer_t buffer;
	std::string fileType = SetupBuffer(url, buffer, 20480, SIZE_T_MAX);

	NSUserDefaults* defaults = [[NSUserDefaults alloc] initWithSuiteName:@"com.macromates.TextMate"];
	BOOL darkMode = CurrentDarkMode();
	NSString* themeUUID = [defaults stringForKey:darkMode ? @"darkModeThemeUUID" : @"universalThemeUUID"];
	if(!themeUUID.length || !bundles::lookup(to_s(themeUUID)))
		themeUUID = ThemeUUIDFallback(darkMode);

	settings_t const settings = settings_for_path(to_s(url.path ?: @""), fileType);
	theme_ptr theme;
	NSFont* font = [NSFont userFixedPitchFontOfSize:0];
	NSAttributedString* output = CreateAttributedString(buffer, to_s(themeUUID ?: @""), settings.get(kSettingsFontNameKey, to_s([font fontName])), static_cast<size_t>(settings.get(kSettingsFontSizeKey, (double)[font pointSize])), &theme);
	if(output)
	{
		if(outBackgroundColor)
			*outBackgroundColor = theme ? [NSColor colorWithCGColor:theme->background(fileType)] : [NSColor textBackgroundColor];
		return output;
	}

	if(outBackgroundColor)
		*outBackgroundColor = NSColor.textBackgroundColor;
	return PlainTextAttributedString(buffer, font, NSColor.textColor, NSColor.textBackgroundColor);
}

NSAttributedString* QLCreateThumbnailString (NSURL* url)
{
	Initialize();
	ng::buffer_t buffer;
	SetupBuffer(url, buffer, 1024, 50);

	NSFont* font = [NSFont userFixedPitchFontOfSize:4];
	NSString* themeUUID = ThemeUUIDFallback(NO);
	NSAttributedString* output = CreateAttributedString(buffer, to_s(themeUUID ?: @""), to_s([font fontName]), [font pointSize]);
	if(output)
		return output;
	return PlainTextAttributedString(buffer, font, NSColor.blackColor, NSColor.whiteColor);
}
