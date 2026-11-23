// iOS keyboard and safe-area metrics, and image pasting, for Volt's ui2
// screens. The iOS build compiles V's C output as Objective-C (manual
// reference counting), so this can use UIKit directly.
#ifndef VOLT_PLATFORM_IOS_H
#define VOLT_PLATFORM_IOS_H

#import <UIKit/UIKit.h>
#import <ImageIO/ImageIO.h>
#import <PhotosUI/PhotosUI.h>
#import <SafariServices/SafariServices.h>
#import <objc/runtime.h>

// V's iOS println goes through this (thirdparty/ios/ios.m), but V emits no
// prototype for it, which current clang rejects.
void WrappedNSLog(const char *message, ...);

static double volt_ios_keyboard_h = 0;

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
// Read and resize there, then publish the finished PNG on the main queue.
struct VoltPhotoResult {
	int request;
	int status;
	int width;
	int height;
	int len;
	unsigned char *data;
};

static struct VoltPhotoResult volt_ios_photo_result;
static int volt_ios_photo_next = 0;
static int volt_ios_photo_request = 0;
static void (*volt_ios_photo_cb)(void) = NULL;

static NSData *volt_ios_wallpaper_png(NSURL *file, NSUInteger limit) {
	if (file == nil) return nil;
	CGImageSourceRef source = CGImageSourceCreateWithURL((CFURLRef)file, NULL);
	if (source == NULL) return nil;
	NSData *data = nil;
	for (NSNumber *side in @[@1024, @768, @512, @320]) {
		NSDictionary *options = @{
			(NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
			(NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES,
			(NSString *)kCGImageSourceThumbnailMaxPixelSize: side,
		};
		CGImageRef thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, (CFDictionaryRef)options);
		if (thumbnail == NULL) break;
		NSData *png = UIImagePNGRepresentation([UIImage imageWithCGImage:thumbnail]);
		CFRelease(thumbnail);
		if (png.length > 0 && png.length <= limit) {
			data = png;
			break;
		}
	}
	CFRelease(source);
	return data;
}

static void volt_ios_finish_photo(int request, NSData *png, int status) {
	if (request != volt_ios_photo_request) return;
	volt_ios_photo_request = 0;
	free(volt_ios_photo_result.data);
	volt_ios_photo_result = (struct VoltPhotoResult){.request = request, .status = status};
	if (png.length > 0) {
		volt_ios_photo_result.data = malloc(png.length);
		if (volt_ios_photo_result.data != NULL) {
			memcpy(volt_ios_photo_result.data, png.bytes, png.length);
			volt_ios_photo_result.len = (int)png.length;
		} else {
			volt_ios_photo_result.status = 2;
		}
	}
	if (volt_ios_photo_cb) volt_ios_photo_cb();
}

@interface VoltWallpaperPicker : NSObject <PHPickerViewControllerDelegate>
@property(nonatomic, assign) NSUInteger pngLimit;
@end

@implementation VoltWallpaperPicker
- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
	int request = volt_ios_photo_request;
	NSUInteger limit = self.pngLimit;
	[picker dismissViewControllerAnimated:YES completion:nil];
	NSItemProvider *provider = results.firstObject.itemProvider;
	if (provider == nil) {
		volt_ios_finish_photo(request, nil, 0);
		return;
	}
	[provider loadFileRepresentationForTypeIdentifier:@"public.image"
		completionHandler:^(NSURL *file, NSError *error) {
			@autoreleasepool {
				NSData *png = error == nil ? volt_ios_wallpaper_png(file, limit) : nil;
				dispatch_async(dispatch_get_main_queue(), ^{
					volt_ios_finish_photo(request, png, png == nil ? 2 : 0);
				});
			}
		}];
}
@end

static int volt_ios_pick_wallpaper(int limit, void (*cb)(void)) {
	if (limit <= 0 || volt_ios_photo_request != 0) return 0;
	UIViewController *root = nil;
	for (UIWindow *window in [UIApplication sharedApplication].windows) {
		if (window.isKeyWindow) {
			root = window.rootViewController;
			break;
		}
	}
	if (root == nil || root.presentedViewController != nil) return 0;
	static VoltWallpaperPicker *delegate;
	if (delegate == nil) delegate = [[VoltWallpaperPicker alloc] init];
	delegate.pngLimit = (NSUInteger)limit;
	PHPickerConfiguration *config = [[PHPickerConfiguration alloc] init];
	config.filter = [PHPickerFilter imagesFilter];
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

static int volt_ios_take_photo(struct VoltPhotoResult *result) {
	*result = volt_ios_photo_result;
	volt_ios_photo_result = (struct VoltPhotoResult){0};
	return result->request != 0;
}

static void (*volt_ios_workspace_closed)(void);

@interface VoltWorkspaceDelegate : NSObject <SFSafariViewControllerDelegate>
@end

@implementation VoltWorkspaceDelegate
- (void)safariViewControllerDidFinish:(SFSafariViewController *)controller {
	if (volt_ios_workspace_closed) volt_ios_workspace_closed();
}
@end

static int volt_ios_open_web_workspace(const char *url, void (*closed)(void)) {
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
