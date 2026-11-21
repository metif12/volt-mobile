// iOS keyboard and safe-area metrics for Volt's ui2 screens. The iOS build
// compiles V's C output as Objective-C, so this can use UIKit directly.
#ifndef VOLT_PLATFORM_IOS_H
#define VOLT_PLATFORM_IOS_H

#import <UIKit/UIKit.h>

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

#endif
