#ifndef VOLT_MUSIC_IOS_H
#define VOLT_MUSIC_IOS_H

#import <AVFoundation/AVFoundation.h>
#import <ImageIO/ImageIO.h>
#import <MediaPlayer/MediaPlayer.h>
#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <string.h>

static const NSUInteger volt_music_limit = 20 * 1024 * 1024;
static AVAudioPlayer *volt_music_player;
static NSMutableArray<NSArray<NSString *> *> *volt_music_queue;
static NSInteger volt_music_index = -1;
static int volt_music_mode;
static BOOL volt_music_start(NSString *path);
static void volt_music_publish(void);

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

static void volt_music_release(void) {
	if (volt_music_player == nil) return;
	[volt_music_player stop];
	[volt_music_player release];
	volt_music_player = nil;
}

static void volt_music_stop(void) {
	BOOL had = volt_music_player != nil;
	volt_music_release();
	volt_music_index = -1;
	volt_music_publish();
	if (had) {
		[[AVAudioSession sharedInstance] setActive:NO
			withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
	}
}

static BOOL volt_music_activate(void) {
	AVAudioSession *session = [AVAudioSession sharedInstance];
	return [session setCategory:AVAudioSessionCategoryPlayback error:nil] && [session setActive:YES error:nil];
}

static NSInteger volt_music_find(NSString *path) {
	for (NSUInteger i = 0; i < volt_music_queue.count; i++) {
		if ([volt_music_queue[i][0] isEqualToString:path]) return (NSInteger)i;
	}
	return -1;
}

static BOOL volt_music_resume(void) {
	if (volt_music_player == nil || !volt_music_activate() || ![volt_music_player play]) return NO;
	volt_music_publish();
	return YES;
}

static void volt_music_pause(void) {
	if (volt_music_player == nil) return;
	[volt_music_player pause];
	volt_music_publish();
	[[AVAudioSession sharedInstance] setActive:NO
		withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
}

static BOOL volt_music_skip(int delta) {
	if (volt_music_player == nil) return NO;
	NSInteger count = (NSInteger)volt_music_queue.count;
	if ((delta < 0 && volt_music_player.currentTime > 3) || count < 2 || volt_music_index < 0) {
		volt_music_player.currentTime = 0;
		if (!volt_music_player.isPlaying) return volt_music_resume();
		volt_music_publish();
		return YES;
	}
	volt_music_index = (volt_music_index + delta + count) % count;
	return volt_music_start(volt_music_queue[volt_music_index][0]);
}

@interface VoltMusicPlayback : NSObject <AVAudioPlayerDelegate>
@end

@implementation VoltMusicPlayback
- (void)audioPlayerDidFinishPlaying:(AVAudioPlayer *)player successfully:(BOOL)flag {
	if (player != volt_music_player) return;
	if (volt_music_mode == 2 && flag) {
		player.currentTime = 0;
		[player play];
		volt_music_publish();
		return;
	}
	NSInteger next = volt_music_index + 1;
	if (volt_music_index < 0 || next >= (NSInteger)volt_music_queue.count) {
		if (volt_music_mode != 1 || volt_music_queue.count == 0) {
			volt_music_stop();
			return;
		}
		next = 0;
	}
	volt_music_index = next;
	volt_music_start(volt_music_queue[next][0]);
}
- (void)audioPlayerDecodeErrorDidOccur:(AVAudioPlayer *)player error:(NSError *)error {
	if (player == volt_music_player) volt_music_stop();
}
@end

static BOOL volt_music_start(NSString *path) {
	static VoltMusicPlayback *delegate;
	volt_music_release();
	if (delegate == nil) delegate = [[VoltMusicPlayback alloc] init];
	volt_music_player = [[AVAudioPlayer alloc] initWithContentsOfURL:[NSURL fileURLWithPath:path] error:nil];
	volt_music_player.delegate = delegate;
	if (volt_music_player != nil && volt_music_activate() && [volt_music_player play]) {
		volt_music_publish();
		return YES;
	}
	volt_music_stop();
	return NO;
}

static void volt_music_commands(void) {
	static BOOL ready;
	if (ready) return;
	ready = YES;
	MPRemoteCommandCenter *center = [MPRemoteCommandCenter sharedCommandCenter];
	[center.playCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *event) {
		return volt_music_resume() ? MPRemoteCommandHandlerStatusSuccess : MPRemoteCommandHandlerStatusCommandFailed;
	}];
	[center.pauseCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *event) {
		volt_music_pause();
		return MPRemoteCommandHandlerStatusSuccess;
	}];
	[center.togglePlayPauseCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *event) {
		if (volt_music_player.isPlaying) volt_music_pause(); else volt_music_resume();
		return MPRemoteCommandHandlerStatusSuccess;
	}];
	[center.nextTrackCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *event) {
		return volt_music_skip(1) ? MPRemoteCommandHandlerStatusSuccess : MPRemoteCommandHandlerStatusCommandFailed;
	}];
	[center.previousTrackCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *event) {
		return volt_music_skip(-1) ? MPRemoteCommandHandlerStatusSuccess : MPRemoteCommandHandlerStatusCommandFailed;
	}];
	[center.changePlaybackPositionCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *event) {
		if (volt_music_player == nil) return MPRemoteCommandHandlerStatusNoActionableNowPlayingItem;
		volt_music_player.currentTime = ((MPChangePlaybackPositionCommandEvent *)event).positionTime;
		volt_music_publish();
		return MPRemoteCommandHandlerStatusSuccess;
	}];
}

// Mirrors the current track on the lock screen and in Control Center.
static void volt_music_publish(void) {
	MPNowPlayingInfoCenter *center = [MPNowPlayingInfoCenter defaultCenter];
	if (volt_music_player == nil) {
		center.nowPlayingInfo = nil;
		return;
	}
	volt_music_commands();
	NSString *path = volt_music_player.url.path;
	NSArray<NSString *> *track = volt_music_index >= 0 && volt_music_index < (NSInteger)volt_music_queue.count
		? volt_music_queue[volt_music_index] : nil;
	NSString *title = track != nil && track[1].length > 0 ? track[1] : path.lastPathComponent;
	NSMutableDictionary *info = [NSMutableDictionary dictionaryWithDictionary:@{
		MPMediaItemPropertyTitle: title,
		MPMediaItemPropertyPlaybackDuration: @(volt_music_player.duration),
		MPNowPlayingInfoPropertyElapsedPlaybackTime: @(volt_music_player.currentTime),
		MPNowPlayingInfoPropertyPlaybackRate: @(volt_music_player.isPlaying ? 1.0 : 0.0)
	}];
	if (track != nil && track[2].length > 0) info[MPMediaItemPropertyArtist] = track[2];
	UIImage *cover = [UIImage imageWithContentsOfFile:[path stringByAppendingString:@".jpg"]];
	if (cover != nil) {
		info[MPMediaItemPropertyArtwork] = [[[MPMediaItemArtwork alloc] initWithBoundsSize:cover.size
			requestHandler:^UIImage *(CGSize size) { return cover; }] autorelease];
	}
	center.nowPlayingInfo = info;
}

static int volt_ios_music_command(const char *action, const char *path, int position) {
	if (!strcmp(action, "pick")) return volt_music_pick([NSString stringWithUTF8String:path]);
	if (!strcmp(action, "describe")) return volt_music_describe([NSString stringWithUTF8String:path]);
	if (!strcmp(action, "queue")) {
		if (volt_music_queue == nil) volt_music_queue = [[NSMutableArray alloc] init];
		[volt_music_queue removeAllObjects];
		for (NSString *line in [[NSString stringWithUTF8String:path] componentsSeparatedByString:@"\n"]) {
			NSArray<NSString *> *fields = [line componentsSeparatedByString:@"\t"];
			if (fields.count == 3 && fields[0].length > 0) [volt_music_queue addObject:fields];
		}
		volt_music_mode = position;
		volt_music_index = volt_music_player != nil ? volt_music_find(volt_music_player.url.path) : -1;
		volt_music_publish();
		return (int)volt_music_queue.count;
	}
	if (!strcmp(action, "mode")) {
		volt_music_mode = position;
		return 1;
	}
	if (!strcmp(action, "play")) {
		NSString *file = [NSString stringWithUTF8String:path];
		volt_music_index = volt_music_find(file);
		return volt_music_start(file) ? 1 : 0;
	}
	if (volt_music_player == nil) return !strcmp(action, "index") ? -1 : 0;
	if (!strcmp(action, "state")) return volt_music_player.isPlaying ? 2 : 1;
	if (!strcmp(action, "position")) return (int)(volt_music_player.currentTime * 1000);
	if (!strcmp(action, "index")) return (int)volt_music_index;
	if (!strcmp(action, "seek")) {
		volt_music_player.currentTime = position / 1000.0;
		volt_music_publish();
	}
	if (!strcmp(action, "pause")) volt_music_pause();
	if (!strcmp(action, "resume")) return volt_music_resume() ? 1 : 0;
	if (!strcmp(action, "next")) return volt_music_skip(1) ? 1 : 0;
	if (!strcmp(action, "previous")) return volt_music_skip(-1) ? 1 : 0;
	if (!strcmp(action, "stop")) volt_music_stop();
	return 0;
}

// AVAudioPlayer, its delegate and the remote command handlers all live on
// the main thread.
static int volt_ios_music(const char *action, const char *path, int position) {
	if ([NSThread isMainThread]) return volt_ios_music_command(action, path, position);
	__block int result = 0;
	dispatch_sync(dispatch_get_main_queue(), ^{
		result = volt_ios_music_command(action, path, position);
	});
	return result;
}

#endif
