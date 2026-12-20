// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

// iOS keyboard and safe-area metrics, and image pasting, for Volt's ui
// screens. The iOS build compiles V's C output as Objective-C (manual
// reference counting), so this can use UIKit directly.
#ifndef VOLT_PLATFORM_IOS_H
#define VOLT_PLATFORM_IOS_H

#import <UIKit/UIKit.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <Photos/Photos.h>
#import <PhotosUI/PhotosUI.h>
#import <SafariServices/SafariServices.h>
#import <objc/runtime.h>

// V's iOS println goes through this (thirdparty/ios/ios.m), but V emits no
// prototype for it, which current clang rejects.
void WrappedNSLog(const char *message, ...);

static void volt_ios_set_theme(int dark) {
	dispatch_async(dispatch_get_main_queue(), ^{
		for (UIWindow *window in [UIApplication sharedApplication].windows) {
			if (window.rootViewController != nil) {
				window.overrideUserInterfaceStyle = dark ? UIUserInterfaceStyleDark : UIUserInterfaceStyleLight;
			}
		}
	});
}

static double volt_ios_keyboard_h = 0;

static const char *volt_ios_system_language(void) {
	for (NSString *locale in [NSLocale preferredLanguages]) {
		NSString *language = [[NSLocale localeWithLocaleIdentifier:locale] languageCode];
		if ([language isEqualToString:@"ja"]) return "ja";
		if ([language isEqualToString:@"ru"]) return "ru";
		if ([language isEqualToString:@"en"]) return "en";
	}
	return "en";
}

// volt_ios_observe_keyboard tracks how much of the screen the keyboard covers
// and calls cb on the main queue whenever that changes.
static void volt_ios_observe_keyboard(void (*cb)(void)) {
	[[NSNotificationCenter defaultCenter]
		addObserverForName:UIKeyboardWillChangeFrameNotification
		object:nil
		queue:[NSOperationQueue mainQueue]
		usingBlock:^(NSNotification *note) {
			CGRect end = [note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
			CGFloat screen_h = [UIScreen mainScreen].bounds.size.height;
			double covered = screen_h - end.origin.y;
			volt_ios_keyboard_h = covered > 0 ? covered : 0;
			if (cb) {
				cb();
			}
		}];
	[[NSNotificationCenter defaultCenter]
		addObserverForName:UIKeyboardWillHideNotification
		object:nil
		queue:[NSOperationQueue mainQueue]
		usingBlock:^(NSNotification *note) {
			(void)note;
			volt_ios_keyboard_h = 0;
			if (cb) {
				cb();
			}
		}];
}

static double volt_ios_keyboard_height(void) {
	return volt_ios_keyboard_h;
}

static double volt_ios_safe_bottom(void) {
	for (UIWindow *window in [UIApplication sharedApplication].windows) {
		if (window.isKeyWindow) {
			return window.safeAreaInsets.bottom;
		}
	}
	return 0;
}

// ── Pasting images ────────────────────────────────────────────────

// The upload limit; a larger PNG is offered as JPEG instead.
#define VOLT_IOS_MAX_IMAGE (4 * 1024 * 1024)
#include "video_ios.h"

static int volt_ios_clipboard_has_image(void) {
	// hasImages does not count as reading the clipboard, so it shows no
	// paste prompt.
	return [UIPasteboard generalPasteboard].hasImages ? 1 : 0;
}

// volt_ios_save_clipboard_image writes the clipboard's image to path, in the
// encoding it was copied in when that is one the app sends, otherwise as PNG
// (JPEG when the PNG would be over the upload limit).
static int volt_ios_save_clipboard_image(const char *path) {
	@autoreleasepool {
		UIPasteboard *pasteboard = [UIPasteboard generalPasteboard];
		NSData *data = nil;
		for (NSString *type in @[@"public.png", @"public.jpeg", @"com.compuserve.gif", @"org.webmproject.webp"]) {
			data = [pasteboard dataForPasteboardType:type];
			if (data.length > 0) {
				break;
			}
		}
		if (data.length == 0) {
			UIImage *image = pasteboard.image;
			if (image == nil) {
				return 0;
			}
			data = UIImagePNGRepresentation(image);
			if (data.length > VOLT_IOS_MAX_IMAGE) {
				data = UIImageJPEGRepresentation(image, 0.85);
			}
		}
		if (data.length == 0) {
			return 0;
		}
		return [data writeToFile:[NSString stringWithUTF8String:path] atomically:YES] ? 1 : 0;
	}
}

static void (*volt_ios_paste_cb)(void) = NULL;
static volatile int volt_ios_paste_pending = 0;
static int volt_ios_paste_installed = 0;

// The key command's action, added to the root view controller's class: an
// image is left for the next build to send; anything else goes to the
// focused text field as an ordinary paste.
static void volt_ios_paste_action(id self, SEL cmd, id sender) {
	(void)self;
	(void)cmd;
	if ([UIPasteboard generalPasteboard].hasImages) {
		volt_ios_paste_pending = 1;
		if (volt_ios_paste_cb) {
			volt_ios_paste_cb();
		}
		return;
	}
	[[UIApplication sharedApplication] sendAction:@selector(paste:) to:nil from:sender forEvent:nil];
}

// volt_ios_install_paste_command adds Cmd+V for hardware keyboards (and Mac
// Catalyst), taking priority over the text field's own paste, which ignores
// images. It needs the window's root view controller, so it reports whether
// it is installed and is called again until it is.
static int volt_ios_install_paste_command(void (*cb)(void)) {
	if (volt_ios_paste_installed) {
		return 1;
	}
	UIViewController *root = nil;
	for (UIWindow *window in [UIApplication sharedApplication].windows) {
		if (window.rootViewController != nil) {
			root = window.rootViewController;
			break;
		}
	}
	if (root == nil) {
		return 0;
	}
	SEL action = NSSelectorFromString(@"voltPasteImage:");
	class_addMethod([root class], action, (IMP)volt_ios_paste_action, "v@:@");
	UIKeyCommand *command = [UIKeyCommand keyCommandWithInput:@"v"
		modifierFlags:UIKeyModifierCommand action:action];
	if (@available(iOS 15.0, *)) {
		command.wantsPriorityOverSystemBehavior = YES;
	}
	[root addKeyCommand:command];
	volt_ios_paste_cb = cb;
	volt_ios_paste_installed = 1;
	return 1;
}

// volt_ios_take_paste reports a Cmd+V with an image since the last call.
static int volt_ios_take_paste(void) {
	int pending = volt_ios_paste_pending;
	volt_ios_paste_pending = 0;
	return pending;
}

// The photo provider owns the file until its completion block returns.
// Prepare the selected attachment, then publish the result on the main queue.
struct VoltPhotoResult {
	int request;
	int status;
	int width;
	int height;
	int duration_ms;
	int len;
	unsigned char *data;
	char *name;
};

static struct VoltPhotoResult volt_ios_photo_result;
static int volt_ios_photo_next = 0;
static int volt_ios_photo_request = 0;
static void (*volt_ios_photo_cb)(void) = NULL;

static NSData *volt_ios_prepare_photo(NSURL *file, NSUInteger limit, int *width, int *height) {
	if (file == nil) return nil;
	CGImageSourceRef source = CGImageSourceCreateWithURL((CFURLRef)file, NULL);
	if (source == NULL) return nil;
	NSData *data = nil;
	BOOL wallpaper = limit > 0;
	if (!wallpaper) limit = VOLT_IOS_MAX_IMAGE;
	// Stickers (a 512 KB limit) only show small, so they stay at most 512 px.
	NSArray *sizes = !wallpaper ? @[@2048, @1536, @1024, @768]
		: limit <= 512 * 1024 ? @[@512, @384, @256] : @[@1024, @768, @512, @320];
	for (NSNumber *side in sizes) {
		NSDictionary *options = @{
			(NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
			(NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES,
			(NSString *)kCGImageSourceThumbnailMaxPixelSize: side,
		};
		CGImageRef thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, (CFDictionaryRef)options);
		if (thumbnail == NULL) break;
		UIImage *image = [UIImage imageWithCGImage:thumbnail];
		NSData *encoded = wallpaper ? UIImagePNGRepresentation(image) : UIImageJPEGRepresentation(image, 0.85);
		if (encoded.length > 0 && encoded.length <= limit) {
			*width = (int)CGImageGetWidth(thumbnail);
			*height = (int)CGImageGetHeight(thumbnail);
			data = encoded;
		}
		CFRelease(thumbnail);
		if (data != nil) break;
	}
	CFRelease(source);
	return data;
}

static void volt_ios_finish_media(int request, NSData *data, int status, int width, int height, int duration) {
	if (request != volt_ios_photo_request) return;
	volt_ios_photo_request = 0;
	free(volt_ios_photo_result.data);
	free(volt_ios_photo_result.name);
	volt_ios_photo_result = (struct VoltPhotoResult){.request = request, .status = status, .width = width, .height = height, .duration_ms = duration};
	if (data.length > 0) {
		volt_ios_photo_result.data = malloc(data.length);
		if (volt_ios_photo_result.data != NULL) {
			memcpy(volt_ios_photo_result.data, data.bytes, data.length);
			volt_ios_photo_result.len = (int)data.length;
		} else {
			volt_ios_photo_result.status = 2;
		}
	}
	if (volt_ios_photo_cb) volt_ios_photo_cb();
}

// A picked document shares the photo result channel and adds its file name.
static void volt_ios_finish_document(int request, NSData *data, int status, NSString *name) {
	if (request != volt_ios_photo_request) return;
	volt_ios_photo_request = 0;
	free(volt_ios_photo_result.data);
	free(volt_ios_photo_result.name);
	volt_ios_photo_result = (struct VoltPhotoResult){.request = request, .status = status};
	if (name != nil) volt_ios_photo_result.name = strdup(name.UTF8String);
	if (data.length > 0) {
		volt_ios_photo_result.data = malloc(data.length);
		if (volt_ios_photo_result.data != NULL) {
			memcpy(volt_ios_photo_result.data, data.bytes, data.length);
			volt_ios_photo_result.len = (int)data.length;
		} else {
			volt_ios_photo_result.status = 2;
		}
	}
	if (volt_ios_photo_cb) volt_ios_photo_cb();
}

static void volt_ios_finish_photo(int request, NSData *data, int status, int width, int height) {
	volt_ios_finish_media(request, data, status, width, height, 0);
}

#include "circle_ios.h"

@interface VoltMediaPicker : NSObject <PHPickerViewControllerDelegate>
@property(nonatomic, assign) NSUInteger pngLimit;
@property(nonatomic, assign) VoltVideoText translateVideo;
@end

@implementation VoltMediaPicker
- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
	int request = volt_ios_photo_request;
	NSUInteger limit = self.pngLimit;
	NSItemProvider *provider = results.firstObject.itemProvider;
	if (limit == 0 && [provider hasItemConformingToTypeIdentifier:@"public.movie"]) {
		UIViewController *root = picker.presentingViewController;
		VoltVideoText translate = self.translateVideo;
		[picker dismissViewControllerAnimated:YES completion:^{
			[provider loadFileRepresentationForTypeIdentifier:@"public.movie"
				completionHandler:^(NSURL *file, NSError *error) {
					volt_ios_prepare_video(error == nil ? file : nil, root, translate, ^(NSData *data, int status) {
						dispatch_async(dispatch_get_main_queue(), ^{
							volt_ios_finish_photo(request, data, status, 0, 0);
						});
					});
				}];
		}];
		return;
	}
	[picker dismissViewControllerAnimated:YES completion:nil];
	if (provider == nil) {
		volt_ios_finish_photo(request, nil, 0, 0, 0);
		return;
	}
	[provider loadFileRepresentationForTypeIdentifier:@"public.image"
		completionHandler:^(NSURL *file, NSError *error) {
			@autoreleasepool {
				int width = 0, height = 0;
				NSData *data = error == nil ? volt_ios_prepare_photo(file, limit, &width, &height) : nil;
				dispatch_async(dispatch_get_main_queue(), ^{
					volt_ios_finish_photo(request, data, data == nil ? 2 : 0, width, height);
				});
			}
		}];
}
@end

static int volt_ios_pick_photo(int limit, VoltVideoText translate, void (*cb)(void)) {
	if (limit < 0 || volt_ios_photo_request != 0) return 0;
	UIViewController *root = nil;
	for (UIWindow *window in [UIApplication sharedApplication].windows) {
		if (window.isKeyWindow) {
			root = window.rootViewController;
			break;
		}
	}
	if (root == nil || root.presentedViewController != nil) return 0;
	static VoltMediaPicker *delegate;
	if (delegate == nil) delegate = [[VoltMediaPicker alloc] init];
	delegate.pngLimit = (NSUInteger)limit;
	delegate.translateVideo = translate;
	PHPickerConfiguration *config = [[PHPickerConfiguration alloc] init];
	config.filter = limit > 0 ? [PHPickerFilter imagesFilter] : [PHPickerFilter anyFilterMatchingSubfilters:
		@[[PHPickerFilter imagesFilter], [PHPickerFilter videosFilter]]];
	config.preferredAssetRepresentationMode = PHPickerConfigurationAssetRepresentationModeCurrent;
	config.selectionLimit = 1;
	PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:config];
	[config release];
	picker.delegate = delegate;
	int request = ++volt_ios_photo_next;
	volt_ios_photo_request = request;
	volt_ios_photo_cb = cb;
	[root presentViewController:picker animated:YES completion:nil];
	[picker release];
	return request;
}

@interface VoltDocumentPicker : NSObject <UIDocumentPickerDelegate>
@end

@implementation VoltDocumentPicker
- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
	int request = volt_ios_photo_request;
	if (request == 0) return;
	NSURL *url = urls.firstObject;
	if (url == nil) {
		volt_ios_finish_document(request, nil, 0, nil);
		return;
	}
	BOOL scoped = [url startAccessingSecurityScopedResource];
	NSData *data = [NSData dataWithContentsOfURL:url];
	if (scoped) [url stopAccessingSecurityScopedResource];
	if (data.length > 32 * 1024 * 1024) {
		volt_ios_finish_document(request, nil, 8, nil);
		return;
	}
	volt_ios_finish_document(request, data, data == nil ? 2 : 0, url.lastPathComponent);
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
	if (volt_ios_photo_request != 0) volt_ios_finish_document(volt_ios_photo_request, nil, 0, nil);
}
@end

static int volt_ios_pick_file(void (*cb)(void)) {
	if (volt_ios_photo_request != 0) return 0;
	UIViewController *root = nil;
	for (UIWindow *window in [UIApplication sharedApplication].windows) {
		if (window.isKeyWindow) {
			root = window.rootViewController;
			break;
		}
	}
	if (root == nil || root.presentedViewController != nil) return 0;
	static VoltDocumentPicker *delegate;
	if (delegate == nil) delegate = [[VoltDocumentPicker alloc] init];
	UIDocumentPickerViewController *picker =
		[[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeItem] asCopy:YES];
	picker.delegate = delegate;
	int request = ++volt_ios_photo_next;
	volt_ios_photo_request = request;
	volt_ios_photo_cb = cb;
	[root presentViewController:picker animated:YES completion:nil];
	[picker release];
	return request;
}

@interface VoltCameraPicker : NSObject <UIImagePickerControllerDelegate, UINavigationControllerDelegate>
@property(nonatomic, assign) BOOL video;
@property(nonatomic, assign) VoltVideoText translateVideo;
@end

@implementation VoltCameraPicker
- (void)imagePickerController:(UIImagePickerController *)picker didFinishPickingMediaWithInfo:(NSDictionary<UIImagePickerControllerInfoKey,id> *)info {
	int request = volt_ios_photo_request;
	if (request == 0) {
		[picker dismissViewControllerAnimated:YES completion:nil];
		return;
	}
	if (!self.video) {
		UIImage *image = info[UIImagePickerControllerOriginalImage];
		NSData *data = image == nil ? nil : UIImageJPEGRepresentation(image, 0.85);
		int width = image == nil ? 0 : (int)image.size.width;
		int height = image == nil ? 0 : (int)image.size.height;
		volt_ios_finish_photo(request, data, data == nil ? 2 : 0, width, height);
		[picker dismissViewControllerAnimated:YES completion:nil];
		return;
	}
	NSURL *file = info[UIImagePickerControllerMediaURL];
	UIViewController *root = picker.presentingViewController;
	VoltVideoText translate = self.translateVideo;
	[picker dismissViewControllerAnimated:YES completion:^{
		volt_ios_prepare_video(file, root, translate, ^(NSData *data, int status) {
			dispatch_async(dispatch_get_main_queue(), ^{
				volt_ios_finish_photo(request, data, status, 0, 0);
			});
		});
	}];
}

- (void)imagePickerControllerDidCancel:(UIImagePickerController *)picker {
	int request = volt_ios_photo_request;
	[picker dismissViewControllerAnimated:YES completion:nil];
	if (request != 0) volt_ios_finish_photo(request, nil, 0, 0, 0);
}
@end

static int volt_ios_start_camera(int video, VoltVideoText translate, void (*cb)(void)) {
	if (volt_ios_photo_request != 0) return 0;
	if (![UIImagePickerController isSourceTypeAvailable:UIImagePickerControllerSourceTypeCamera]) return 0;
	UIViewController *root = nil;
	for (UIWindow *window in [UIApplication sharedApplication].windows) {
		if (window.isKeyWindow) {
			root = window.rootViewController;
			break;
		}
	}
	if (root == nil || root.presentedViewController != nil) return 0;
	static VoltCameraPicker *delegate;
	if (delegate == nil) delegate = [[VoltCameraPicker alloc] init];
	delegate.video = video != 0;
	delegate.translateVideo = translate;
	UIImagePickerController *picker = [[UIImagePickerController alloc] init];
	picker.sourceType = UIImagePickerControllerSourceTypeCamera;
	if (video) {
		picker.mediaTypes = @[UTTypeMovie.identifier];
		picker.videoMaximumDuration = 120;
		picker.videoQuality = UIImagePickerControllerQualityTypeHigh;
	}
	picker.delegate = delegate;
	int request = ++volt_ios_photo_next;
	volt_ios_photo_request = request;
	volt_ios_photo_cb = cb;
	[root presentViewController:picker animated:YES completion:nil];
	[picker release];
	return request;
}

static int volt_ios_take_photo(struct VoltPhotoResult *result) {
	*result = volt_ios_photo_result;
	volt_ios_photo_result = (struct VoltPhotoResult){0};
	return result->request != 0;
}

// One save at a time; the pending file and callback live in these statics.
static NSString *volt_ios_gallery_file;
static BOOL volt_ios_gallery_video;
static void (*volt_ios_gallery_done)(int);

static void volt_ios_gallery_finish(int result) {
	if (volt_ios_gallery_done) volt_ios_gallery_done(result);
	volt_ios_gallery_done = NULL;
	[volt_ios_gallery_file release];
	volt_ios_gallery_file = nil;
}

// Saves a downloaded image or video to the photo library. Returns 3 while the
// outcome is pending; done is then called on the main thread with 0 saved,
// 1 no permission, or 2 failed.
static int volt_ios_save_to_gallery(const char *path, int video, void (*done)(int)) {
	// A save is already running; its completion updates the status.
	if (volt_ios_gallery_file != nil) return 3;
	NSString *file = [NSString stringWithUTF8String:path];
	if (file == nil || ![[NSFileManager defaultManager] fileExistsAtPath:file]) return 2;
	volt_ios_gallery_file = [file retain];
	volt_ios_gallery_video = video != 0;
	volt_ios_gallery_done = done;
	[PHPhotoLibrary requestAuthorizationForAccessLevel:PHAccessLevelAddOnly handler:^(PHAuthorizationStatus status) {
		if (status != PHAuthorizationStatusAuthorized && status != PHAuthorizationStatusLimited) {
			dispatch_async(dispatch_get_main_queue(), ^{ volt_ios_gallery_finish(1); });
			return;
		}
		NSURL *url = [NSURL fileURLWithPath:volt_ios_gallery_file];
		[[PHPhotoLibrary sharedPhotoLibrary] performChanges:^{
			if (volt_ios_gallery_video) [PHAssetChangeRequest creationRequestForAssetFromVideoAtFileURL:url];
			else [PHAssetChangeRequest creationRequestForAssetFromImageAtFileURL:url];
		} completionHandler:^(BOOL success, NSError *error) {
			dispatch_async(dispatch_get_main_queue(), ^{ volt_ios_gallery_finish(success ? 0 : 2); });
		}];
	}];
	return 3;
}

static void (*volt_ios_workspace_closed)(void);

@interface VoltWorkspaceDelegate : NSObject <SFSafariViewControllerDelegate>
@end

@implementation VoltWorkspaceDelegate
- (void)safariViewControllerDidFinish:(SFSafariViewController *)controller {
	if (volt_ios_workspace_closed) volt_ios_workspace_closed();
}
@end

static int volt_ios_open_browser(const char *url, void (*closed)(void)) {
	NSURL *address = [NSURL URLWithString:[NSString stringWithUTF8String:url]];
	if (address == nil) return 0;
	UIViewController *root = nil;
	for (UIWindow *window in [UIApplication sharedApplication].windows) {
		if (window.isKeyWindow) {
			root = window.rootViewController;
			break;
		}
	}
	if (root == nil || root.presentedViewController != nil) return 0;
	static VoltWorkspaceDelegate *delegate;
	if (delegate == nil) delegate = [[VoltWorkspaceDelegate alloc] init];
	volt_ios_workspace_closed = closed;
	SFSafariViewController *browser = [[SFSafariViewController alloc] initWithURL:address];
	browser.delegate = delegate;
	browser.preferredBarTintColor = [UIColor colorWithRed:22.0/255 green:24.0/255 blue:31.0/255 alpha:1];
	[root presentViewController:browser animated:YES completion:nil];
	[browser release];
	return 1;
}

#endif
