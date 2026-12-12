// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>

static NSString *const volt_call_scheme = @"volt-call";
static NSString *const volt_call_host = @"localhost";
static NSString *const volt_call_url = @"volt-call://localhost/";

typedef void (*VoltCallEvent)(int, const char *, const char *);

@interface VoltCallWebView : NSObject <WKURLSchemeHandler, WKNavigationDelegate,
	WKUIDelegate, WKScriptMessageHandler> {
	@public
	WKWebView *view;
	NSData *page;
	NSDictionary *options;
	int generation;
	VoltCallEvent event;
	BOOL speakerOverride;
}
- (void)close;
- (void)command:(NSString *)action argument:(NSString *)argument;
- (void)setSpeaker:(BOOL)enabled;
@end

static VoltCallWebView *volt_call_webview;
static void volt_ios_close_voice(void);

static bool volt_ios_voice_supported(void) {
	// Catalyst's WKWebView doesn't expose the WebRTC APIs available on iOS.
	return !TARGET_OS_MACCATALYST;
}

@implementation VoltCallWebView

- (void)emit:(NSString *)kind value:(NSString *)value {
	if (self == volt_call_webview) {
		event(generation, kind.UTF8String, value.UTF8String);
	}
}

- (void)webView:(WKWebView *)webView startURLSchemeTask:(id<WKURLSchemeTask>)task {
	NSURL *url = task.request.URL;
	if (![url.absoluteString isEqualToString:volt_call_url]) {
		[task didFailWithError:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorResourceUnavailable
			userInfo:nil]];
		return;
	}
	NSURLResponse *response = [[NSURLResponse alloc] initWithURL:url MIMEType:@"text/html"
		expectedContentLength:page.length textEncodingName:@"UTF-8"];
	[task didReceiveResponse:response];
	[task didReceiveData:page];
	[task didFinish];
	[response release];
}

- (void)webView:(WKWebView *)webView stopURLSchemeTask:(id<WKURLSchemeTask>)task {}

- (void)webView:(WKWebView *)webView decidePolicyForNavigationAction:(WKNavigationAction *)action
	decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
	BOOL local = action.targetFrame.isMainFrame
		&& [action.request.URL.absoluteString isEqualToString:volt_call_url];
	decisionHandler(local ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
}

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
	[webView callAsyncJavaScript:@"volt_start_call(action, argument)"
		arguments:options inFrame:nil inContentWorld:WKContentWorld.pageWorld
		completionHandler:^(id result, NSError *error) {
			if (error) [self emit:@"error" value:@"Could not open call audio"];
		}];
}

- (void)webView:(WKWebView *)webView didFailProvisionalNavigation:(WKNavigation *)navigation
	withError:(NSError *)error {
	[self emit:@"error" value:@"Could not open call audio"];
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView {
	[self emit:@"error" value:@"Voice call audio stopped"];
}

- (void)webView:(WKWebView *)webView requestMediaCapturePermissionForOrigin:(WKSecurityOrigin *)origin
	initiatedByFrame:(WKFrameInfo *)frame type:(WKMediaCaptureType)type
	decisionHandler:(void (^)(WKPermissionDecision))decisionHandler {
	BOOL local = self == volt_call_webview && frame.isMainFrame && webView == view
		&& [origin.protocol isEqualToString:volt_call_scheme] && [origin.host isEqualToString:volt_call_host]
		&& [frame.request.URL.absoluteString isEqualToString:volt_call_url];
	decisionHandler(local ? WKPermissionDecisionGrant : WKPermissionDecisionDeny);
}

- (void)userContentController:(WKUserContentController *)controller
	didReceiveScriptMessage:(WKScriptMessage *)message {
	if (!message.frameInfo.isMainFrame || message.webView != view
		|| ![message.body isKindOfClass:NSDictionary.class]) return;
	NSString *kind = message.body[@"kind"];
	NSString *value = message.body[@"value"];
	if ([kind isKindOfClass:NSString.class] && [value isKindOfClass:NSString.class]) {
		[self emit:kind value:value];
	}
}

- (void)command:(NSString *)action argument:(NSString *)argument {
	[view callAsyncJavaScript:@"volt_call_command(action, argument)"
		arguments:@{@"action": action, @"argument": argument} inFrame:nil
		inContentWorld:WKContentWorld.pageWorld completionHandler:^(id result, NSError *error) {
			if (!error) return;
			if ([action isEqualToString:@"camera"]) {
				[self emit:@"notice" value:@"Could not open the camera"];
				[self emit:@"camera_done" value:@""];
			} else if ([action isEqualToString:@"apply_answer"]) {
				[self emit:@"error" value:@"Could not connect the call"];
			}
		}];
}

- (void)setSpeaker:(BOOL)enabled {
	AVAudioSession *session = AVAudioSession.sharedInstance;
	AVAudioSessionCategoryOptions options = session.categoryOptions;
	// WebKit can use VideoChat, whose default output is the speaker.
	if (![session.category isEqualToString:AVAudioSessionCategoryPlayAndRecord]
		|| [session.mode isEqualToString:AVAudioSessionModeVideoChat]
		|| (options & AVAudioSessionCategoryOptionDefaultToSpeaker)) {
		if (![session setCategory:AVAudioSessionCategoryPlayAndRecord mode:AVAudioSessionModeVoiceChat
			options:(options & ~AVAudioSessionCategoryOptionDefaultToSpeaker) error:nil]) {
			[self emit:@"speaker_done" value:@""];
			return;
		}
	}
	AVAudioSessionPortOverride route = enabled ? AVAudioSessionPortOverrideSpeaker : AVAudioSessionPortOverrideNone;
	if ([session overrideOutputAudioPort:route error:nil]) {
		speakerOverride = enabled;
		[self emit:@"speaker_done" value:enabled ? @"true" : @"false"];
	} else {
		[self emit:@"speaker_done" value:@""];
	}
}

- (void)backgrounded:(NSNotification *)notification {
	[self emit:@"error" value:@"Call ended when Volt left the foreground"];
	volt_ios_close_voice();
}

- (void)close {
	[[NSNotificationCenter defaultCenter] removeObserver:self];
	if (speakerOverride) {
		[AVAudioSession.sharedInstance overrideOutputAudioPort:AVAudioSessionPortOverrideNone error:nil];
	}
	[view.configuration.userContentController removeScriptMessageHandlerForName:@"voltVoice"];
	view.navigationDelegate = nil;
	view.UIDelegate = nil;
	[view stopLoading];
	[view removeFromSuperview];
	[view release];
	view = nil;
}

- (void)dealloc {
	[page release];
	[options release];
	[super dealloc];
}

@end

static void volt_ios_close_voice(void) {
	VoltCallWebView *call = volt_call_webview;
	volt_call_webview = nil;
	[call close];
	[call release];
}

static void volt_ios_start_voice(int generation, const char *html, const char *action,
	const char *argument, VoltCallEvent event) {
	volt_ios_close_voice();
	UIWindow *window = nil;
	for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
		if (![scene isKindOfClass:UIWindowScene.class]) continue;
		window = ((UIWindowScene *)scene).keyWindow;
		if (window) break;
	}
	if (!window) {
		event(generation, "error", "Could not open call audio");
		return;
	}
	VoltCallWebView *call = [[VoltCallWebView alloc] init];
	volt_call_webview = call;
	call->generation = generation;
	call->event = event;
	call->page = [[NSData alloc] initWithBytes:html length:strlen(html)];
	call->options = [[NSDictionary alloc] initWithObjectsAndKeys:@(action), @"action", @(argument), @"argument", nil];
	WKWebViewConfiguration *config = [[WKWebViewConfiguration alloc] init];
	config.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
	config.allowsInlineMediaPlayback = YES;
	config.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeNone;
	[config setURLSchemeHandler:call forURLScheme:volt_call_scheme];
	[config.userContentController addScriptMessageHandler:call name:@"voltVoice"];
	call->view = [[WKWebView alloc] initWithFrame:CGRectMake(0, 0, 1, 1) configuration:config];
	[config release];
	call->view.opaque = NO;
	call->view.backgroundColor = UIColor.clearColor;
	call->view.userInteractionEnabled = NO;
	call->view.accessibilityElementsHidden = YES;
	call->view.navigationDelegate = call;
	call->view.UIDelegate = call;
	// The declarative UI reorders the root controller's subviews on every render.
	[window addSubview:call->view];
	[[NSNotificationCenter defaultCenter] addObserver:call selector:@selector(backgrounded:)
		name:UIApplicationDidEnterBackgroundNotification object:nil];
	[call->view loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:volt_call_url]]];
}

static void volt_ios_voice_command(int generation, const char *action, const char *argument) {
	VoltCallWebView *call = volt_call_webview;
	if (!call || call->generation != generation) return;
	if (strcmp(action, "close") == 0) {
		volt_ios_close_voice();
	} else if (strcmp(action, "speaker") == 0) {
		[call setSpeaker:strcmp(argument, "true") == 0];
	} else if (strcmp(action, "video_frame") == 0) {
		double x, y, width, height;
		if (sscanf(argument, "%lf,%lf,%lf,%lf", &x, &y, &width, &height) == 4) {
			UIWindow *window = call->view.window;
			call->view.frame = [window.rootViewController.view convertRect:CGRectMake(x, y, width, height)
				toView:window];
		} else {
			call->view.frame = CGRectMake(0, 0, 1, 1);
		}
	} else {
		[call command:@(action) argument:@(argument)];
	}
}
