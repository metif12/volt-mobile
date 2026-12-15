// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

#ifndef VOLT_VIDEO_IOS_H
#define VOLT_VIDEO_IOS_H

#import <AVFoundation/AVFoundation.h>
#import <AVKit/AVKit.h>
#import <objc/runtime.h>
#include "video_crop_ios.h"

typedef const char *(*VoltVideoText)(const char *);
typedef void (^VoltVideoResult)(NSData *, int);
typedef void (^VoltVideoSelection)(CMTimeRange, NSInteger, CGRect);

static const double volt_ios_max_clip_seconds = 120;
static const NSInteger volt_ios_video_resolutions[] = {0, 720, 480, 320};

static NSURL *volt_ios_video_temp(NSString *extension) {
	NSString *name = [[[NSUUID UUID] UUIDString] stringByAppendingPathExtension:extension];
	return [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:name]];
}

static CGRect volt_ios_video_bounds(AVAssetTrack *track) {
	return CGRectApplyAffineTransform((CGRect){CGPointZero, track.naturalSize}, track.preferredTransform);
}

static AVVideoComposition *volt_ios_video_composition(AVURLAsset *asset, AVAssetTrack *track,
	NSInteger maxSide, CGRect crop) {
	BOOL cropped = !CGRectEqualToRect(crop, volt_full_video_frame);
	if (!cropped && maxSide <= 0) return nil;
	CGRect bounds = volt_video_subrect(volt_ios_video_bounds(track), crop);
	CGFloat longest = MAX(bounds.size.width, bounds.size.height);
	if (CGRectIsEmpty(bounds) || (!cropped && longest <= maxSide)) return nil;

	CGFloat scale = maxSide > 0 ? MIN(1, maxSide / longest) : 1;
	CGSize size = CGSizeMake(MAX(2, floor(bounds.size.width * scale / 2) * 2),
		MAX(2, floor(bounds.size.height * scale / 2) * 2));
	CGFloat sx = size.width / bounds.size.width, sy = size.height / bounds.size.height;
	scale = cropped ? MAX(sx, sy) : MIN(sx, sy);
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
@property(nonatomic, retain) UIButton *cropButton;
@property(nonatomic, retain) UIStackView *cropControls;
@property(nonatomic, retain) VoltVideoCropView *cropView;
@property(nonatomic, retain) UISegmentedControl *resolutionControl;
@property(nonatomic, copy) VoltVideoSelection selected;
@property(nonatomic, assign) VoltVideoText translate;
@property(nonatomic, assign) double duration;
@property(nonatomic, assign) double start;
@property(nonatomic, assign) double end;
@property(nonatomic, assign) BOOL previewing;
@property(nonatomic, assign) CGSize videoSize;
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
	self.cropView = [[[VoltVideoCropView alloc] initWithFrame:preview.bounds] autorelease];
	self.cropView.videoSize = self.videoSize;
	[preview addSubview:self.cropView];
	[scroll.panGestureRecognizer requireGestureRecognizerToFail:self.cropView.pan];

	self.playButton = [UIButton buttonWithType:UIButtonTypeSystem];
	[self.playButton setTitle:[self text:"Play selection"] forState:UIControlStateNormal];
	[self.playButton addTarget:self action:@selector(togglePreview) forControlEvents:UIControlEventTouchUpInside];
	[self.playButton.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
	self.cropButton = [UIButton buttonWithType:UIButtonTypeSystem];
	[self.cropButton setTitle:[self text:"Crop"] forState:UIControlStateNormal];
	[self.cropButton addTarget:self action:@selector(toggleCrop) forControlEvents:UIControlEventTouchUpInside];
	UIStackView *actions = [[[UIStackView alloc] initWithArrangedSubviews:@[self.playButton, self.cropButton]] autorelease];
	actions.distribution = UIStackViewDistributionFillEqually;

	UILabel *cropHint = [[[UILabel alloc] init] autorelease];
	cropHint.text = [self text:"Drag the edges or corners to crop."];
	cropHint.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
	cropHint.textColor = UIColor.secondaryLabelColor;
	cropHint.numberOfLines = 0;
	UIButton *resetCrop = [UIButton buttonWithType:UIButtonTypeSystem];
	[resetCrop setTitle:[self text:"Reset crop"] forState:UIControlStateNormal];
	[resetCrop addTarget:self.cropView action:@selector(resetCrop) forControlEvents:UIControlEventTouchUpInside];
	self.cropControls = [[[UIStackView alloc] initWithArrangedSubviews:@[cropHint, resetCrop]] autorelease];
	self.cropControls.axis = UILayoutConstraintAxisVertical;
	self.cropControls.hidden = YES;

	self.startLabel = [[[UILabel alloc] init] autorelease];
	self.endLabel = [[[UILabel alloc] init] autorelease];
	self.startSlider = [self trimSlider];
	self.endSlider = [self trimSlider];
	self.end = MIN(self.duration, volt_ios_max_clip_seconds);
	[self updateTrimLabels];

	UILabel *resolutionLabel = [[[UILabel alloc] init] autorelease];
	resolutionLabel.text = [self text:"Resolution"];
	NSMutableArray *resolutions = [NSMutableArray arrayWithObject:[self text:"Auto"]];
	for (NSUInteger index = 1; index < sizeof(volt_ios_video_resolutions) / sizeof(volt_ios_video_resolutions[0]); index++) {
		[resolutions addObject:[NSString stringWithFormat:[self text:"%ld px"], (long)volt_ios_video_resolutions[index]]];
	}
	self.resolutionControl = [[[UISegmentedControl alloc] initWithItems:resolutions] autorelease];
	self.resolutionControl.selectedSegmentIndex = 0;
	self.resolutionControl.accessibilityLabel = resolutionLabel.text;
	NSMutableArray *controls = [NSMutableArray arrayWithArray:@[
		preview, actions, self.cropControls, self.startLabel, self.startSlider, self.endLabel, self.endSlider,
		resolutionLabel, self.resolutionControl
	]];
	if (self.duration > volt_ios_max_clip_seconds) {
		UILabel *limit = [[[UILabel alloc] init] autorelease];
		limit.text = [self text:"Select up to 2 minutes."];
		limit.numberOfLines = 0;
		[controls insertObject:limit atIndex:3];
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

- (void)toggleCrop {
	BOOL editing = !self.cropView.userInteractionEnabled;
	self.cropView.userInteractionEnabled = editing;
	[self.cropView setNeedsDisplay];
	self.cropControls.hidden = !editing;
	[self.cropButton setTitle:[self text:(editing ? "Done" : "Crop")] forState:UIControlStateNormal];
}

- (void)completeEdit:(CMTimeRange)range {
	if (self.selected == nil) return;
	[self stopPreview];
	NSInteger maxSide = volt_ios_video_resolutions[self.resolutionControl.selectedSegmentIndex];
	CGRect crop = self.cropView.crop;
	VoltVideoSelection selected = self.selected;
	[self dismissViewControllerAnimated:YES completion:^{ selected(range, maxSide, crop); }];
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
	[_cropButton release];
	[_cropControls release];
	[_cropView release];
	[_resolutionControl release];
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
			AVAssetTrack *track = [asset tracksWithMediaType:AVMediaTypeVideo].firstObject;
			CGRect videoBounds = track == nil ? CGRectZero : volt_ios_video_bounds(track);
			if (!isfinite(duration) || duration <= 0 || CGRectIsEmpty(videoBounds)) {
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
				editor.videoSize = videoBounds.size;
				editor.selected = ^(CMTimeRange range, NSInteger maxSide, CGRect crop) {
					if (!CMTIMERANGE_IS_VALID(range)) {
						[[NSFileManager defaultManager] removeItemAtURL:source error:nil];
						done(nil, 0);
						return;
					}
					dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
						AVVideoComposition *composition = volt_ios_video_composition(asset, track, maxSide, crop);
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

// Pinch zoom and pan for the system video player. The system controls stay
// untouched: only the video content view is transformed.
static char volt_video_zoom_key;

@interface VoltVideoZoom : NSObject <UIGestureRecognizerDelegate>
@property(nonatomic, assign) AVPlayerViewController *viewer;
@property(nonatomic, assign) UIView *content;
@property(nonatomic, assign) CGFloat scale;
@property(nonatomic, assign) CGPoint offset;
- (void)attach:(AVPlayerViewController *)viewer;
@end

@implementation VoltVideoZoom

- (void)attach:(AVPlayerViewController *)viewer {
	self.viewer = viewer;
	self.content = viewer.contentView;
	if (self.content == nil) return;
	self.scale = 1;
	self.offset = CGPointZero;
	UIPinchGestureRecognizer *pinch = [[[UIPinchGestureRecognizer alloc] initWithTarget:self
		action:@selector(pinch:)] autorelease];
	pinch.delegate = self;
	pinch.cancelsTouchesInView = NO;
	[self.content addGestureRecognizer:pinch];
	UIPanGestureRecognizer *pan = [[[UIPanGestureRecognizer alloc] initWithTarget:self
		action:@selector(pan:)] autorelease];
	pan.delegate = self;
	pan.maximumNumberOfTouches = 1;
	pan.cancelsTouchesInView = NO;
	[self.content addGestureRecognizer:pan];
}

- (void)pinch:(UIPinchGestureRecognizer *)gesture {
	if (gesture.state != UIGestureRecognizerStateBegan
		&& gesture.state != UIGestureRecognizerStateChanged) return;
	self.scale = MAX(1, MIN(4, self.scale * gesture.scale));
	gesture.scale = 1;
	[self apply];
}

- (void)pan:(UIPanGestureRecognizer *)gesture {
	CGPoint delta = [gesture translationInView:self.content];
	[gesture setTranslation:CGPointZero inView:self.content];
	if (self.scale <= 1) return;
	self.offset = CGPointMake(self.offset.x + delta.x, self.offset.y + delta.y);
	[self apply];
}

- (void)apply {
	CGSize size = self.viewer.view.bounds.size;
	CGFloat maxX = MAX(0, (size.width * self.scale - size.width) / 2);
	CGFloat maxY = MAX(0, (size.height * self.scale - size.height) / 2);
	CGFloat x = MAX(-maxX, MIN(maxX, self.offset.x));
	CGFloat y = MAX(-maxY, MIN(maxY, self.offset.y));
	self.offset = CGPointMake(x, y);
	self.content.transform = CGAffineTransformConcat(CGAffineTransformMakeScale(self.scale, self.scale),
		CGAffineTransformMakeTranslation(x, y));
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture
	shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
	return YES;
}

@end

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
	[root presentViewController:viewer animated:YES completion:^{
		[viewer.player play];
		VoltVideoZoom *zoom = [[VoltVideoZoom alloc] init];
		[zoom attach:viewer];
		objc_setAssociatedObject(viewer, &volt_video_zoom_key, zoom, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
		[zoom release];
	}];
	[viewer release];
}

#endif
