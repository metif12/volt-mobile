#ifndef VOLT_MUSIC_IOS_H
#define VOLT_MUSIC_IOS_H

#import <AVFoundation/AVFoundation.h>
#import <ImageIO/ImageIO.h>
#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <string.h>

static const NSUInteger volt_music_limit = 20 * 1024 * 1024;
static AVAudioPlayer *volt_music_player;

static void volt_music_finish_pick(NSString *path, NSString *result) {
	[result writeToFile:[path stringByAppendingString:@".result"]
		atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

@interface VoltMusicPicker : NSObject <UIDocumentPickerDelegate>
@property (nonatomic, copy) NSString *destination;
@end

@implementation VoltMusicPicker
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
	volt_music_finish_pick(self.destination, @"cancelled");
	self.destination = nil;
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
	NSString *path = self.destination;
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		NSURL *url = urls.firstObject;
		BOOL scoped = [url startAccessingSecurityScopedResource];
		NSString *result = @"error";
		NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
		__block NSString *outcome = nil;
		[coordinator coordinateReadingItemAtURL:url options:0 error:nil byAccessor:^(NSURL *file) {
			NSNumber *size = nil;
			if (![file getResourceValue:&size forKey:NSURLFileSizeKey error:nil]) return;
			if (size.unsignedLongLongValue > volt_music_limit) {
				outcome = [@"too-large" retain];
			} else if (size.unsignedLongLongValue > 0 &&
				[[NSFileManager defaultManager] copyItemAtURL:file toURL:[NSURL fileURLWithPath:path] error:nil]) {
				outcome = [[@"name:" stringByAppendingString:url.lastPathComponent] retain];
			}
		}];
		[coordinator release];
		if (scoped) [url stopAccessingSecurityScopedResource];
		if (outcome) result = outcome;
		volt_music_finish_pick(path, result);
		[outcome release];
		dispatch_async(dispatch_get_main_queue(), ^{
			self.destination = nil;
		});
	});
}
@end

static int volt_music_pick(NSString *path) {
	static VoltMusicPicker *delegate;
	UIViewController *root = nil;
	for (UIWindow *window in UIApplication.sharedApplication.windows) {
		if (window.isKeyWindow) {
			root = window.rootViewController;
			break;
		}
	}
	if (root == nil || root.presentedViewController != nil || delegate.destination != nil) return 0;
	if (delegate == nil) delegate = [[VoltMusicPicker alloc] init];
	delegate.destination = path;
	UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc]
		initForOpeningContentTypes:@[UTTypeMP3] asCopy:NO];
	picker.delegate = delegate;
	[root presentViewController:picker animated:YES completion:nil];
	[picker release];
	return 1;
}

static int volt_music_describe(NSString *path) {
	@autoreleasepool {
		NSURL *url = [NSURL fileURLWithPath:path];
		AVAudioPlayer *audio = [[AVAudioPlayer alloc] initWithContentsOfURL:url fileTypeHint:AVFileTypeMPEGLayer3 error:nil];
		int duration = (int)(audio.duration * 1000);
		[audio release];
		if (duration <= 0) return 0;
		AVURLAsset *asset = [AVURLAsset URLAssetWithURL:url options:nil];
		NSMutableDictionary *tags = [NSMutableDictionary dictionaryWithObject:@(duration) forKey:@"duration_ms"];
		NSArray *metadata = asset.commonMetadata;
		for (AVMetadataItem *item in metadata) {
			if ([item.commonKey isEqualToString:AVMetadataCommonKeyTitle] && item.stringValue != nil) {
				tags[@"title"] = item.stringValue;
			} else if ([item.commonKey isEqualToString:AVMetadataCommonKeyArtist] && item.stringValue != nil) {
				tags[@"artist"] = item.stringValue;
			} else if ([item.commonKey isEqualToString:AVMetadataCommonKeyArtwork] && item.dataValue != nil) {
				CGImageSourceRef source = CGImageSourceCreateWithData((CFDataRef)item.dataValue, NULL);
				if (source == NULL) continue;
				NSDictionary *options = @{
					(id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
					(id)kCGImageSourceCreateThumbnailWithTransform: @YES,
					(id)kCGImageSourceThumbnailMaxPixelSize: @256
				};
				CGImageRef cover = CGImageSourceCreateThumbnailAtIndex(source, 0, (CFDictionaryRef)options);
				CFRelease(source);
				if (cover == NULL) continue;
				NSData *jpeg = UIImageJPEGRepresentation([UIImage imageWithCGImage:cover], 0.75);
				CGImageRelease(cover);
				[jpeg writeToFile:[path stringByAppendingString:@".jpg"] atomically:YES];
			}
		}
		NSData *json = [NSJSONSerialization dataWithJSONObject:tags options:0 error:nil];
		return [json writeToFile:[path stringByAppendingString:@".tags"] atomically:YES] ? 1 : 0;
	}
}

static void volt_music_stop(void) {
	if (volt_music_player == nil) return;
	[volt_music_player stop];
	[volt_music_player release];
	volt_music_player = nil;
	[[AVAudioSession sharedInstance] setActive:NO
		withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
}

static BOOL volt_music_activate(void) {
	AVAudioSession *session = [AVAudioSession sharedInstance];
	return [session setCategory:AVAudioSessionCategoryPlayback error:nil] && [session setActive:YES error:nil];
}

@interface VoltMusicPlayback : NSObject <AVAudioPlayerDelegate>
@end

@implementation VoltMusicPlayback
- (void)audioPlayerDidFinishPlaying:(AVAudioPlayer *)player successfully:(BOOL)flag {
	if (player == volt_music_player) volt_music_stop();
}
- (void)audioPlayerDecodeErrorDidOccur:(AVAudioPlayer *)player error:(NSError *)error {
	if (player == volt_music_player) volt_music_stop();
}
@end

static int volt_ios_music(const char *action, const char *path, int position) {
	if (!strcmp(action, "pick")) return volt_music_pick([NSString stringWithUTF8String:path]);
	if (!strcmp(action, "describe")) return volt_music_describe([NSString stringWithUTF8String:path]);
	if (!strcmp(action, "play")) {
		volt_music_stop();
		NSURL *url = [NSURL fileURLWithPath:[NSString stringWithUTF8String:path]];
		volt_music_player = [[AVAudioPlayer alloc] initWithContentsOfURL:url error:nil];
		static VoltMusicPlayback *delegate;
		if (delegate == nil) delegate = [[VoltMusicPlayback alloc] init];
		volt_music_player.delegate = delegate;
		if (volt_music_player != nil && volt_music_activate() && [volt_music_player play]) return 1;
		volt_music_stop();
	}
	if (volt_music_player == nil) return 0;
	if (!strcmp(action, "state")) return volt_music_player.isPlaying ? 2 : 1;
	if (!strcmp(action, "position")) return (int)(volt_music_player.currentTime * 1000);
	if (!strcmp(action, "seek")) volt_music_player.currentTime = position / 1000.0;
	if (!strcmp(action, "pause")) {
		[volt_music_player pause];
		[[AVAudioSession sharedInstance] setActive:NO
			withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
	}
	if (!strcmp(action, "resume")) return volt_music_activate() && [volt_music_player play];
	if (!strcmp(action, "stop")) volt_music_stop();
	return 0;
}

#endif
