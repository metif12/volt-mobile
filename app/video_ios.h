#ifndef VOLT_VIDEO_IOS_H
#define VOLT_VIDEO_IOS_H

#import <AVFoundation/AVFoundation.h>
#import <AVKit/AVKit.h>

static NSURL *volt_ios_video_temp(NSString *extension) {
	NSString *name = [[[NSUUID UUID] UUIDString] stringByAppendingPathExtension:extension];
	return [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:name]];
}

static void volt_ios_export_video(AVURLAsset *asset, BOOL smaller, void (^done)(NSData *, int)) {
	NSString *preset = smaller ? AVAssetExportPresetLowQuality : AVAssetExportPresetMediumQuality;
	AVAssetExportSession *exporter = [[AVAssetExportSession alloc] initWithAsset:asset presetName:preset];
	if (exporter == nil) {
		done(nil, 5);
		return;
	}
	NSURL *output = volt_ios_video_temp(@"mp4");
	exporter.outputURL = output;
	exporter.outputFileType = AVFileTypeMPEG4;
	exporter.shouldOptimizeForNetworkUse = YES;
	[exporter exportAsynchronouslyWithCompletionHandler:^{
		@autoreleasepool {
			NSNumber *size = nil;
			[output getResourceValue:&size forKey:NSURLFileSizeKey error:nil];
			BOOL oversized = size.unsignedLongLongValue > VOLT_IOS_MAX_IMAGE;
			NSData *video = exporter.status == AVAssetExportSessionStatusCompleted && !oversized
				? [NSData dataWithContentsOfURL:output] : nil;
			[[NSFileManager defaultManager] removeItemAtURL:output error:nil];
			if (video.length > 0) done(video, 0);
			else if (!smaller) volt_ios_export_video(asset, YES, done);
			else done(nil, oversized ? 6 : 5);
		}
	}];
	[exporter release];
}

// PHPicker's temporary URL is only valid during its completion handler.
static void volt_ios_prepare_video(NSURL *file, void (^done)(NSData *, int)) {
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
	AVURLAsset *asset = [AVURLAsset URLAssetWithURL:source options:nil];
	[asset loadValuesAsynchronouslyForKeys:@[@"duration", @"tracks"] completionHandler:^{
		@autoreleasepool {
			double duration = CMTimeGetSeconds(asset.duration);
			if (!isfinite(duration) || duration <= 0 || duration > 120 ||
				[asset tracksWithMediaType:AVMediaTypeVideo].count == 0) {
				[[NSFileManager defaultManager] removeItemAtURL:source error:nil];
				done(nil, duration > 120 ? 4 : 5);
				return;
			}
			volt_ios_export_video(asset, NO, ^(NSData *data, int status) {
				[[NSFileManager defaultManager] removeItemAtURL:source error:nil];
				done(data, status);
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
