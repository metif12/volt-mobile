#ifndef VOLT_VIDEO_IOS_H
#define VOLT_VIDEO_IOS_H

#import <AVFoundation/AVFoundation.h>
#import <AVKit/AVKit.h>

typedef const char *(*VoltVideoText)(const char *);
typedef void (^VoltVideoResult)(NSData *, int);
typedef void (^VoltVideoSelection)(CMTimeRange, NSInteger);

static const double volt_ios_max_clip_seconds = 120;
static const NSInteger volt_ios_video_sizes[] = {0, 720, 480, 320};

static NSURL *volt_ios_video_temp(NSString *extension) {
	NSString *name = [[[NSUUID UUID] UUIDString] stringByAppendingPathExtension:extension];
	return [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:name]];
}

static AVVideoComposition *volt_ios_resize_video(AVURLAsset *asset, NSInteger maxSide) {
	if (maxSide <= 0) return nil;
	AVAssetTrack *track = [asset tracksWithMediaType:AVMediaTypeVideo].firstObject;
	CGRect bounds = CGRectApplyAffineTransform((CGRect){CGPointZero, track.naturalSize}, track.preferredTransform);
	CGFloat longest = MAX(bounds.size.width, bounds.size.height);
	if (longest <= maxSide || CGRectIsEmpty(bounds)) return nil;

	CGFloat scale = maxSide / longest;
	CGSize size = CGSizeMake(MAX(2, floor(bounds.size.width * scale / 2) * 2),
		MAX(2, floor(bounds.size.height * scale / 2) * 2));
	scale = MIN(size.width / bounds.size.width, size.height / bounds.size.height);
	CGAffineTransform transform = CGAffineTransformConcat(track.preferredTransform,
		CGAffineTransformMakeTranslation(-CGRectGetMinX(bounds), -CGRectGetMinY(bounds)));
	transform = CGAffineTransformConcat(transform, CGAffineTransformMakeScale(scale, scale));
	transform = CGAffineTransformConcat(transform, CGAffineTransformMakeTranslation(
		(size.width - bounds.size.width * scale) / 2, (size.height - bounds.size.height * scale) / 2));

	AVMutableVideoCompositionLayerInstruction *layer =
		[AVMutableVideoCompositionLayerInstruction videoCompositionLayerInstructionWithAssetTrack:track];
	[layer setTransform:transform atTime:kCMTimeZero];
	AVMutableVideoCompositionInstruction *instruction = [AVMutableVideoCompositionInstruction videoCompositionInstruction];
	instruction.timeRange = CMTimeRangeMake(kCMTimeZero, asset.duration);
	instruction.layerInstructions = @[layer];
	AVMutableVideoComposition *composition = [AVMutableVideoComposition videoComposition];
	composition.instructions = @[instruction];
	composition.renderSize = size;
	double rate = track.nominalFrameRate;
	composition.frameDuration = CMTimeMakeWithSeconds(1.0 / (rate > 0 ? MIN(rate, 30) : 30), 60000);
	return composition;
}

static void volt_ios_export_video(AVURLAsset *asset, CMTimeRange range, AVVideoComposition *composition,
	int quality, VoltVideoResult done) {
	NSArray *presets = @[AVAssetExportPresetLowQuality, AVAssetExportPresetMediumQuality,
		AVAssetExportPresetHighestQuality];
	NSString *preset = presets[quality];
	AVAssetExportSession *exporter = [[AVAssetExportSession alloc] initWithAsset:asset presetName:preset];
	if (exporter == nil) {
		if (quality > 0) volt_ios_export_video(asset, range, composition, quality - 1, done);
		else done(nil, 5);
		return;
	}
	NSURL *output = volt_ios_video_temp(@"mp4");
	exporter.outputURL = output;
	exporter.outputFileType = AVFileTypeMPEG4;
	exporter.shouldOptimizeForNetworkUse = YES;
	exporter.timeRange = range;
	exporter.videoComposition = composition;
	[exporter exportAsynchronouslyWithCompletionHandler:^{
		@autoreleasepool {
			NSNumber *size = nil;
			[output getResourceValue:&size forKey:NSURLFileSizeKey error:nil];
			BOOL oversized = size.unsignedLongLongValue > VOLT_IOS_MAX_IMAGE;
			NSData *video = exporter.status == AVAssetExportSessionStatusCompleted && !oversized
				? [NSData dataWithContentsOfURL:output] : nil;
			[[NSFileManager defaultManager] removeItemAtURL:output error:nil];
			if (video.length > 0) done(video, 0);
			else if (quality > 0) volt_ios_export_video(asset, range, composition, quality - 1, done);
			else done(nil, oversized ? 6 : 5);
		}
	}];
	[exporter release];
}

@interface VoltVideoPreview : UIView
@end

@implementation VoltVideoPreview
+ (Class)layerClass { return [AVPlayerLayer class]; }
@end

@interface VoltVideoEditor : UIViewController
@property(nonatomic, retain) AVPlayer *player;
@property(nonatomic, retain) UISlider *startSlider;
@property(nonatomic, retain) UISlider *endSlider;
@property(nonatomic, retain) UILabel *startLabel;
@property(nonatomic, retain) UILabel *endLabel;
@property(nonatomic, retain) UIButton *playButton;
@property(nonatomic, retain) UISegmentedControl *sizeControl;
@property(nonatomic, copy) VoltVideoSelection selected;
@property(nonatomic, assign) VoltVideoText translate;
@property(nonatomic, assign) double duration;
@property(nonatomic, assign) double start;
@property(nonatomic, assign) double end;
@property(nonatomic, assign) BOOL previewing;
@end

@implementation VoltVideoEditor

- (NSString *)text:(const char *)key {
	return [NSString stringWithUTF8String:self.translate(key)];
}

- (UISlider *)trimSlider {
	UISlider *slider = [[[UISlider alloc] init] autorelease];
	slider.maximumValue = self.duration;
	[slider.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
	[slider addTarget:self action:@selector(trimChanged:) forControlEvents:UIControlEventValueChanged];
	return slider;
}

- (void)viewDidLoad {
	[super viewDidLoad];
	self.title = [self text:"Edit video"];
	UIBarButtonItem *cancel = [[UIBarButtonItem alloc] initWithTitle:[self text:"Cancel"]
		style:UIBarButtonItemStylePlain target:self action:@selector(cancelEdit)];
	UIBarButtonItem *next = [[UIBarButtonItem alloc] initWithTitle:[self text:"Continue"]
		style:UIBarButtonItemStyleDone target:self action:@selector(acceptEdit)];
	self.navigationItem.leftBarButtonItem = cancel;
	self.navigationItem.rightBarButtonItem = next;
	[cancel release];
	[next release];
	self.view.backgroundColor = UIColor.systemBackgroundColor;

	UIScrollView *scroll = [[[UIScrollView alloc] init] autorelease];
	scroll.translatesAutoresizingMaskIntoConstraints = NO;
	[self.view addSubview:scroll];
	UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
	[NSLayoutConstraint activateConstraints:@[
		[scroll.topAnchor constraintEqualToAnchor:safe.topAnchor],
		[scroll.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
		[scroll.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
		[scroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
	]];

	VoltVideoPreview *preview = [[[VoltVideoPreview alloc] init] autorelease];
	preview.backgroundColor = UIColor.blackColor;
	((AVPlayerLayer *)preview.layer).player = self.player;
	[preview.heightAnchor constraintEqualToConstant:200].active = YES;
	self.playButton = [UIButton buttonWithType:UIButtonTypeSystem];
	[self.playButton setTitle:[self text:"Play selection"] forState:UIControlStateNormal];
	[self.playButton addTarget:self action:@selector(togglePreview) forControlEvents:UIControlEventTouchUpInside];
	[self.playButton.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;

	self.startLabel = [[[UILabel alloc] init] autorelease];
	self.endLabel = [[[UILabel alloc] init] autorelease];
	self.startSlider = [self trimSlider];
	self.endSlider = [self trimSlider];
	self.end = MIN(self.duration, volt_ios_max_clip_seconds);
	[self updateTrimLabels];

	UILabel *sizeLabel = [[[UILabel alloc] init] autorelease];
	sizeLabel.text = [self text:"Video size"];
	NSMutableArray *sizes = [NSMutableArray arrayWithObject:[self text:"Auto"]];
	for (NSUInteger index = 1; index < sizeof(volt_ios_video_sizes) / sizeof(volt_ios_video_sizes[0]); index++) {
		[sizes addObject:[NSString stringWithFormat:[self text:"%ld px"], (long)volt_ios_video_sizes[index]]];
	}
	self.sizeControl = [[[UISegmentedControl alloc] initWithItems:sizes] autorelease];
	self.sizeControl.selectedSegmentIndex = 0;
	self.sizeControl.accessibilityLabel = sizeLabel.text;
	NSMutableArray *controls = [NSMutableArray arrayWithArray:@[
		preview, self.playButton, self.startLabel, self.startSlider, self.endLabel, self.endSlider,
		sizeLabel, self.sizeControl
	]];
	if (self.duration > volt_ios_max_clip_seconds) {
		UILabel *limit = [[[UILabel alloc] init] autorelease];
		limit.text = [self text:"Select up to 2 minutes."];
		limit.numberOfLines = 0;
		[controls insertObject:limit atIndex:2];
	}
	UIStackView *content = [[[UIStackView alloc] initWithArrangedSubviews:controls] autorelease];
	content.axis = UILayoutConstraintAxisVertical;
	content.spacing = 8;
	[content setCustomSpacing:16 afterView:self.endSlider];
	content.translatesAutoresizingMaskIntoConstraints = NO;
	[scroll addSubview:content];
	[NSLayoutConstraint activateConstraints:@[
		[content.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:12],
		[content.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-16],
		[content.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor constant:20],
		[content.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor constant:-20],
		[content.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-40],
	]];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(previewEnded:)
		name:AVPlayerItemDidPlayToEndTimeNotification object:self.player.currentItem];
}

- (NSString *)timeText:(double)seconds {
	long centiseconds = (long)floor(seconds * 100);
	return [NSString stringWithFormat:@"%ld:%02ld.%02ld", centiseconds / 6000,
		centiseconds / 100 % 60, centiseconds % 100];
}

- (void)updateTrimLabels {
	self.startSlider.value = self.start;
	self.endSlider.value = self.end;
	self.startLabel.text = [NSString stringWithFormat:[self text:"Start: %@"], [self timeText:self.start]];
	self.endLabel.text = [NSString stringWithFormat:[self text:"End: %@"], [self timeText:self.end]];
	self.startSlider.accessibilityLabel = self.startLabel.text;
	self.endSlider.accessibilityLabel = self.endLabel.text;
}

- (void)trimChanged:(UISlider *)slider {
	double minimum = MIN(0.25, self.duration);
	BOOL start = slider == self.startSlider;
	if (start) {
		self.start = MIN(slider.value, self.duration - minimum);
		self.end = MAX(self.start + minimum, MIN(self.end, self.start + volt_ios_max_clip_seconds));
	} else {
		self.end = MIN(self.duration, MAX(slider.value, minimum));
		self.start = MIN(self.end - minimum, MAX(self.start, self.end - volt_ios_max_clip_seconds));
	}
	[self updateTrimLabels];
	[self stopPreview];
	double time = start ? self.start : MAX(0, self.end - 1.0 / 60);
	[self.player seekToTime:CMTimeMakeWithSeconds(time, 60000) toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
}

- (void)togglePreview {
	if (self.previewing) {
		[self stopPreview];
		return;
	}
	self.previewing = YES;
	[self.playButton setTitle:[self text:"Pause"] forState:UIControlStateNormal];
	self.player.currentItem.forwardPlaybackEndTime = CMTimeMakeWithSeconds(self.end, 60000);
	[self.player seekToTime:CMTimeMakeWithSeconds(self.start, 60000)
		toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
	[self.player play];
}

- (void)stopPreview {
	self.previewing = NO;
	[self.player pause];
	self.player.currentItem.forwardPlaybackEndTime = kCMTimeInvalid;
	[self.playButton setTitle:[self text:"Play selection"] forState:UIControlStateNormal];
}

- (void)previewEnded:(NSNotification *)notification {
	dispatch_async(dispatch_get_main_queue(), ^{ [self stopPreview]; });
}

- (void)completeEdit:(CMTimeRange)range {
	if (self.selected == nil) return;
	[self stopPreview];
	NSInteger maxSide = volt_ios_video_sizes[self.sizeControl.selectedSegmentIndex];
	VoltVideoSelection selected = self.selected;
	[self dismissViewControllerAnimated:YES completion:^{ selected(range, maxSide); }];
	self.selected = nil;
}

- (void)cancelEdit {
	[self completeEdit:kCMTimeRangeInvalid];
}

- (BOOL)accessibilityPerformEscape {
	[self cancelEdit];
	return YES;
}

- (void)acceptEdit {
	CMTime start = CMTimeMakeWithSeconds(self.start, 60000);
	CMTime end = CMTimeMinimum(CMTimeMakeWithSeconds(self.end, 60000), self.player.currentItem.asset.duration);
	[self completeEdit:CMTimeRangeFromTimeToTime(start, end)];
}

- (void)dealloc {
	[[NSNotificationCenter defaultCenter] removeObserver:self];
	[_player release];
	[_startSlider release];
	[_endSlider release];
	[_startLabel release];
	[_endLabel release];
	[_playButton release];
	[_sizeControl release];
	[_selected release];
	[super dealloc];
}

@end

// PHPicker's temporary URL is only valid during its completion handler.
static void volt_ios_prepare_video(NSURL *file, UIViewController *root, VoltVideoText translate, VoltVideoResult done) {
	NSNumber *size = nil;
	if (file == nil || ![file getResourceValue:&size forKey:NSURLFileSizeKey error:nil]) {
		done(nil, 5);
		return;
	}
	if (size.unsignedLongLongValue > 128 * 1024 * 1024) {
		done(nil, 3);
		return;
	}
	NSURL *source = volt_ios_video_temp(file.pathExtension.length > 0 ? file.pathExtension : @"mov");
	if (![[NSFileManager defaultManager] copyItemAtURL:file toURL:source error:nil]) {
		done(nil, 5);
		return;
	}
	AVURLAsset *asset = [AVURLAsset URLAssetWithURL:source options:@{AVURLAssetPreferPreciseDurationAndTimingKey: @YES}];
	[asset loadValuesAsynchronouslyForKeys:@[@"duration", @"tracks"] completionHandler:^{
		@autoreleasepool {
			double duration = CMTimeGetSeconds(asset.duration);
			if (!isfinite(duration) || duration <= 0 ||
				[asset tracksWithMediaType:AVMediaTypeVideo].count == 0) {
				[[NSFileManager defaultManager] removeItemAtURL:source error:nil];
				done(nil, 5);
				return;
			}
			dispatch_async(dispatch_get_main_queue(), ^{
				if (root.view.window == nil || root.presentedViewController != nil) {
					[[NSFileManager defaultManager] removeItemAtURL:source error:nil];
					done(nil, 1);
					return;
				}
				VoltVideoEditor *editor = [[VoltVideoEditor alloc] init];
				editor.translate = translate;
				editor.player = [AVPlayer playerWithPlayerItem:[AVPlayerItem playerItemWithAsset:asset]];
				editor.duration = duration;
				editor.selected = ^(CMTimeRange range, NSInteger maxSide) {
					if (!CMTIMERANGE_IS_VALID(range)) {
						[[NSFileManager defaultManager] removeItemAtURL:source error:nil];
						done(nil, 0);
						return;
					}
					dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
						AVVideoComposition *composition = volt_ios_resize_video(asset, maxSide);
						volt_ios_export_video(asset, range, composition, maxSide > 0 ? 2 : 1, ^(NSData *data, int status) {
							[[NSFileManager defaultManager] removeItemAtURL:source error:nil];
							done(data, status);
						});
					});
				};
				UINavigationController *sheet = [[UINavigationController alloc] initWithRootViewController:editor];
				sheet.modalPresentationStyle = UIModalPresentationPageSheet;
				sheet.modalInPresentation = YES;
				[root presentViewController:sheet animated:YES completion:nil];
				[sheet release];
				[editor release];
			});
		}
	}];
}

static void volt_ios_play_video(const char *path) {
	NSString *filename = [NSString stringWithUTF8String:path];
	UIViewController *root = nil;
	for (UIWindow *window in UIApplication.sharedApplication.windows) {
		if (window.isKeyWindow) {
			root = window.rootViewController;
			break;
		}
	}
	if (root == nil || root.presentedViewController != nil || filename == nil) return;
	AVPlayerViewController *viewer = [[AVPlayerViewController alloc] init];
	viewer.player = [AVPlayer playerWithURL:[NSURL fileURLWithPath:filename]];
	viewer.modalPresentationStyle = UIModalPresentationFullScreen;
	[root presentViewController:viewer animated:YES completion:^{ [viewer.player play]; }];
	[viewer release];
}

#endif
