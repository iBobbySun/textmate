#ifndef OAK_WEBKIT_H_3R2P0J8N
#define OAK_WEBKIT_H_3R2P0J8N

// Import WebKit headers individually: the umbrella <WebKit/WebKit.h> pulls in
// WKWebsiteDataStore.h, whose <Network/Network.h> import collides with the
// project’s <network/network.h> on case-insensitive file systems.

#import <WebKit/WKFoundation.h>
#import <WebKit/WKPreferences.h>
#import <WebKit/WKWebView.h>
#import <WebKit/WKWebViewConfiguration.h>
#import <WebKit/WKUserContentController.h>
#import <WebKit/WKUserScript.h>
#import <WebKit/WKScriptMessage.h>
#import <WebKit/WKScriptMessageHandler.h>
#import <WebKit/WKNavigationDelegate.h>
#import <WebKit/WKUIDelegate.h>
#import <WebKit/WKNavigationAction.h>
#import <WebKit/WKWindowFeatures.h>
#import <WebKit/WKOpenPanelParameters.h>
#import <WebKit/WKFrameInfo.h>

#endif /* end of include guard: OAK_WEBKIT_H_3R2P0J8N */
