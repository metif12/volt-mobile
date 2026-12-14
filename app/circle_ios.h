// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

// Local recorder, sharing the attachment result queue with the media picker.
#import <WebKit/WebKit.h>

@interface VoltCircleRecorder : NSObject <WKUIDelegate, WKScriptMessageHandler,
	WKNavigationDelegate, WKURLSchemeHandler> {
@public
	WKWebView *web;
	NSData *page;
	NSMutableData *bytes;
	int request;
}
@end

static VoltCircleRecorder *volt_circle;
static void (*volt_record_event)(int);
static void volt_ios_record_events(void (*event)(int)) {
	volt_record_event = event;
}
static NSString *const volt_circle_url = @"volt-circle://localhost/";

@implementation VoltCircleRecorder
- (void)finish:(int)duration {
	if (volt_circle != self) return;
	volt_circle = nil;
	[[NSNotificationCenter defaultCenter] removeObserver:self];
	[web.configuration.userContentController removeScriptMessageHandlerForName:@"circle"];
	web.navigationDelegate = nil;
	web.UIDelegate = nil;
	[web stopLoading];
	[web removeFromSuperview];
	[web release];
	web = nil;
	int status = duration == -1 ? 7 : duration < 0 ? 5 : 0;
	volt_ios_finish_media(request, duration > 0 ? bytes : nil, status, 0, 0, duration);
	[self release];
}
- (void)dealloc {
	[page release];
	[bytes release];
	[super dealloc];
}
- (void)background:(NSNotification *)note { [self finish:0]; }
- (void)webView:(WKWebView *)view startURLSchemeTask:(id<WKURLSchemeTask>)task {
	NSURL *url = task.request.URL;
	if (![url.absoluteString isEqualToString:volt_circle_url]) {
		[task didFailWithError:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorResourceUnavailable userInfo:nil]];
		return;
	}
	NSURLResponse *response = [[NSURLResponse alloc] initWithURL:url MIMEType:@"text/html"
		expectedContentLength:page.length textEncodingName:@"utf-8"];
	[task didReceiveResponse:response];
	[task didReceiveData:page];
	[task didFinish];
	[response release];
}
- (void)webView:(WKWebView *)view stopURLSchemeTask:(id<WKURLSchemeTask>)task {}
- (void)webView:(WKWebView *)view decidePolicyForNavigationAction:(WKNavigationAction *)action
	decisionHandler:(void (^)(WKNavigationActionPolicy))decision {
	decision(action.targetFrame.isMainFrame && [action.request.URL.absoluteString isEqualToString:volt_circle_url]
		? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
}
- (void)webView:(WKWebView *)view requestMediaCapturePermissionForOrigin:(WKSecurityOrigin *)origin
	initiatedByFrame:(WKFrameInfo *)frame type:(WKMediaCaptureType)type
	decisionHandler:(void (^)(WKPermissionDecision))decision {
	BOOL local = web == view && frame.isMainFrame && [origin.protocol isEqualToString:@"volt-circle"]
		&& [origin.host isEqualToString:@"localhost"] && [frame.request.URL.absoluteString isEqualToString:volt_circle_url];
	decision(local ? WKPermissionDecisionGrant : WKPermissionDecisionDeny);
}
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)view { [self finish:-1]; }
- (void)webView:(WKWebView *)view didFailProvisionalNavigation:(WKNavigation *)nav withError:(NSError *)error {
	[self finish:-1];
}
- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
	if (message.webView != web || !message.frameInfo.isMainFrame) return;
	if ([message.body isKindOfClass:NSNumber.class]) {
		[self finish:[message.body intValue]];
	} else if ([message.body isKindOfClass:NSString.class]) {
		NSData *chunk = [[NSData alloc] initWithBase64EncodedString:message.body options:0];
		if (!chunk || bytes.length + chunk.length > 20*1024*1024) [self finish:-2];
		else [bytes appendData:chunk];
		[chunk release];
	}
}
+ (void)installHold:(UIButton *)button {
	UILongPressGestureRecognizer *hold = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(hold:)];
	hold.minimumPressDuration = 0.28;
	[button addGestureRecognizer:hold];
	[hold release];
}
+ (void)hold:(UILongPressGestureRecognizer *)hold {
	static CGPoint start;
	static BOOL locked;
	CGPoint p = [hold locationInView:nil];
	if (hold.state == UIGestureRecognizerStateBegan) {
		start = p;
		locked = NO;
		volt_record_event(0);
	} else if (!locked) {
		if (hold.state == UIGestureRecognizerStateCancelled || start.x-p.x > 68) {
			locked = YES;
			if (volt_circle) [volt_circle finish:0];
			else volt_record_event(2);
		} else if (start.y-p.y > 68) {
			locked = YES;
		} else if (hold.state == UIGestureRecognizerStateEnded) {
			VoltCircleRecorder *recorder = volt_circle;
			if (!recorder) volt_record_event(1);
			else if (recorder->web.loading) [recorder finish:0];
			else [recorder->web evaluateJavaScript:@"releaseHold()" completionHandler:^(id result, NSError *error) {
				if (error) [recorder finish:0];
			}];
		}
	}
}
@end

static int volt_ios_circle(const char *html, void (*cb)(void)) {
	if (volt_ios_photo_request || volt_circle) return 0;
	UIWindow *window = nil;
	for (UIWindow *w in UIApplication.sharedApplication.windows) if (w.isKeyWindow) { window = w; break; }
	if (!window) return 0;
	VoltCircleRecorder *r = [[VoltCircleRecorder alloc] init];
	volt_circle = r;
	r->request = volt_ios_photo_request = ++volt_ios_photo_next;
	volt_ios_photo_cb = cb;
	r->page = [[NSData alloc] initWithBytes:html length:strlen(html)];
	r->bytes = [[NSMutableData alloc] init];
	WKWebViewConfiguration *config = [[WKWebViewConfiguration alloc] init];
	config.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
	config.allowsInlineMediaPlayback = YES;
	config.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeNone;
	[config setURLSchemeHandler:r forURLScheme:@"volt-circle"];
	[config.userContentController addScriptMessageHandler:r name:@"circle"];
	WKWebView *view = r->web = [[WKWebView alloc] initWithFrame:window.bounds configuration:config];
	[config release];
	view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
	view.opaque = NO;
	view.backgroundColor = UIColor.clearColor;
	view.scrollView.backgroundColor = UIColor.clearColor;
	view.scrollView.scrollEnabled = NO;
	view.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
	view.navigationDelegate = r;
	view.UIDelegate = r;
	[window addSubview:view];
	[[NSNotificationCenter defaultCenter] addObserver:r selector:@selector(background:)
		name:UIApplicationDidEnterBackgroundNotification object:nil];
	[view loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:volt_circle_url]]];
	return r->request;
}

@interface VoltCirclePlayer : UIImageView {
	NSString *path;
	AVPlayer *player;
	AVPlayerLayer *videoLayer;
	CAShapeLayer *ring;
	UIImageView *badge;
	NSTimer *timer;
}
@end
static VoltCirclePlayer *volt_audible_circle;

@implementation VoltCirclePlayer
- (instancetype)initWithFrame:(CGRect)frame {
	if ((self = [super initWithFrame:frame])) {
		self.clipsToBounds = YES;
		self.userInteractionEnabled = YES;
		self.backgroundColor = UIColor.darkGrayColor;
		videoLayer = [AVPlayerLayer playerLayerWithPlayer:nil];
		videoLayer.videoGravity = AVLayerVideoGravityResizeAspectFill;
		[self.layer addSublayer:videoLayer];
		ring = [CAShapeLayer layer];
		ring.fillColor = UIColor.clearColor.CGColor;
		ring.strokeColor = UIColor.systemTealColor.CGColor;
		ring.lineWidth = 3;
		ring.strokeEnd = 0;
		[self.layer addSublayer:ring];
		badge = [[[UIImageView alloc] initWithFrame:CGRectZero] autorelease];
		badge.tintColor = UIColor.whiteColor;
		badge.backgroundColor = [UIColor colorWithWhite:0 alpha:.55];
		badge.contentMode = UIViewContentModeCenter;
		badge.layer.cornerRadius = 16;
		[self addSubview:badge];
		UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(toggle)];
		[self addGestureRecognizer:tap];
		[tap release];
	}
	return self;
}
- (void)layoutSubviews {
	[super layoutSubviews];
	CGFloat radius = self.bounds.size.width/2;
	self.layer.cornerRadius = radius;
	badge.frame = CGRectMake(radius-16, radius*1.7-16, 32, 32);
	videoLayer.frame = ring.frame = self.bounds;
	ring.path = [UIBezierPath bezierPathWithArcCenter:CGPointMake(radius,radius) radius:MAX(0,radius-2)
		startAngle:-M_PI_2 endAngle:3*M_PI_2 clockwise:YES].CGPath;
}
- (void)stop {
	if (volt_audible_circle == self) volt_audible_circle = nil;
	[[NSNotificationCenter defaultCenter] removeObserver:self];
	[player pause];
	videoLayer.player = nil;
	[player release];
	player = nil;
	ring.strokeEnd = 0;
}
- (void)setCirclePath:(NSString *)file {
	if ([path isEqualToString:file]) return;
	[self stop];
	[path release];
	path = [file copy];
}
- (void)loop:(NSNotification *)note {
	if (!player) return;
	if (volt_audible_circle == self) volt_audible_circle = nil;
	player.muted = YES;
	[player seekToTime:kCMTimeZero];
	[player play];
}
- (void)toggle {
	if (!player) return;
	if (volt_audible_circle == self) {
		if (player.rate) [player pause]; else [player play];
	} else {
		[volt_audible_circle loop:nil];
		volt_audible_circle = self;
		player.muted = NO;
		[player seekToTime:kCMTimeZero];
		[player play];
	}
}
- (void)refresh:(NSTimer *)tick {
	if (!path || !self.window) return;
	BOOL visible = !volt_circle && UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
	for (UIView *v = self.superview; visible && v; v = v.superview) {
		if (v.hidden || (v.clipsToBounds && !CGRectIntersectsRect(v.bounds,[self convertRect:self.bounds toView:v]))) visible = NO;
	}
	if (!visible) { if (player) [self stop]; return; }
	if (!player) {
		player = [[AVPlayer alloc] initWithURL:[NSURL fileURLWithPath:path]];
		videoLayer.player = player;
		player.muted = YES;
		[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(loop:)
			name:AVPlayerItemDidPlayToEndTimeNotification object:player.currentItem];
		[player play];
	}
	BOOL active = volt_audible_circle == self;
	badge.hidden = active && player.rate > 0;
	badge.image = [UIImage systemImageNamed:active ? @"play.fill" : @"speaker.slash.fill"];
	double duration = CMTimeGetSeconds(player.currentItem.duration);
	ring.strokeEnd = active && duration > 0 ? CMTimeGetSeconds(player.currentTime)/duration : 0;
}
- (void)didMoveToWindow {
	[super didMoveToWindow];
	[timer invalidate];
	timer = nil;
	if (!self.window) { [self stop]; return; }
	timer = [NSTimer scheduledTimerWithTimeInterval:.15 target:self selector:@selector(refresh:) userInfo:nil repeats:YES];
	[self refresh:nil];
}
- (void)dealloc {
	[self stop];
	[path release];
	[super dealloc];
}
@end
