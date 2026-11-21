// iOS keyboard and safe-area metrics, and image pasting, for Volt's ui2
// screens. The iOS build compiles V's C output as Objective-C (manual
// reference counting), so this can use UIKit directly.
#ifndef VOLT_PLATFORM_IOS_H
#define VOLT_PLATFORM_IOS_H

#import <UIKit/UIKit.h>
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

#endif
