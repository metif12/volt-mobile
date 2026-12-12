// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

#ifndef VOLT_MUSIC_IOS_H
#define VOLT_MUSIC_IOS_H

#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <string.h>

static const NSUInteger volt_music_limit = 20 * 1024 * 1024;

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

// Playback, tags and the lock screen controls live in ui (core/audio_apple.h);
// Volt only brings the MP3 picker.
static int volt_ios_music(const char *action, const char *path, int position) {
	(void)position;
	if (!strcmp(action, "pick")) return volt_music_pick([NSString stringWithUTF8String:path]);
	return 0;
}

#endif
