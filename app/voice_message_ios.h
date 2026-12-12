// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

#ifndef VOLT_VOICE_MESSAGE_IOS_H
#define VOLT_VOICE_MESSAGE_IOS_H

#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>
#include <string.h>

static AVAudioRecorder *volt_note_recorder;
static AVAudioPlayer *volt_note_player;
static NSString *volt_note_path;
static int volt_note_id;
static int volt_note_status;

static void volt_note_stop_recording(void) {
	if (!volt_note_recorder) return;
	[volt_note_recorder stop];
	[volt_note_recorder release];
	volt_note_recorder = nil;
	[[AVAudioSession sharedInstance] setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
}

static void volt_note_stop_playing(void) {
	if (!volt_note_player) return;
	[volt_note_player stop];
	[volt_note_player release];
	volt_note_player = nil;
	[[AVAudioSession sharedInstance] setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
}

static void volt_note_clear(int unlink_file) {
	volt_note_stop_recording();
	if (unlink_file && volt_note_path) {
		[[NSFileManager defaultManager] removeItemAtPath:volt_note_path error:nil];
	}
	[volt_note_path release];
	volt_note_path = nil;
	volt_note_id = volt_note_status = 0;
}

static int volt_note_activate(NSString *category) {
	AVAudioSession *session = [AVAudioSession sharedInstance];
	return [session setCategory:category error:nil] && [session setActive:YES error:nil];
}

static void volt_note_start(int id, const char *file) {
	volt_note_clear(1);
	volt_note_stop_playing();
	volt_note_id = id;
	volt_note_status = 1; // opening
	volt_note_path = [[NSString alloc] initWithUTF8String:file];
	[[AVAudioSession sharedInstance] requestRecordPermission:^(BOOL granted) {
		dispatch_async(dispatch_get_main_queue(), ^{
			if (volt_note_id != id) return;
			if (!granted) {
				volt_note_status = -2;
				return;
			}
			if (!volt_note_activate(AVAudioSessionCategoryRecord)) {
				volt_note_status = -1;
				return;
			}
			NSDictionary *settings = @{
				AVFormatIDKey: @(kAudioFormatLinearPCM),
				AVSampleRateKey: @16000,
				AVNumberOfChannelsKey: @1,
				AVLinearPCMBitDepthKey: @16,
				AVLinearPCMIsBigEndianKey: @NO,
				AVLinearPCMIsFloatKey: @NO
			};
			volt_note_recorder = [[AVAudioRecorder alloc]
				initWithURL:[NSURL fileURLWithPath:volt_note_path] settings:settings error:nil];
			if (![volt_note_recorder recordForDuration:120]) {
				volt_note_stop_recording();
				[[AVAudioSession sharedInstance] setActive:NO error:nil];
				volt_note_status = -1;
				return;
			}
			volt_note_status = 2; // recording
		});
	}];
}

static int volt_ios_voice_message(int id, const char *action, const char *path) {
	static BOOL observed;
	if (!observed) {
		observed = YES;
		NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
		[center addObserverForName:UIApplicationDidEnterBackgroundNotification
			object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
				volt_note_clear(1);
				volt_note_stop_playing();
			}];
		[center addObserverForName:AVAudioSessionInterruptionNotification
			object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
				if ([note.userInfo[AVAudioSessionInterruptionTypeKey] integerValue] == AVAudioSessionInterruptionTypeBegan) {
					volt_note_clear(1);
					volt_note_stop_playing();
				}
			}];
	}

	if (!strcmp(action, "start")) {
		volt_note_start(id, path);
	} else if (!strcmp(action, "finish") && volt_note_id == id && volt_note_status == 2) {
		volt_note_stop_recording();
		volt_note_status = 3; // ready
	} else if (!strcmp(action, "status") && volt_note_id == id) {
		if (volt_note_status == 2 && !volt_note_recorder.isRecording) {
			volt_note_stop_recording();
			volt_note_status = 3;
		}
		return volt_note_status;
	} else if (!strcmp(action, "cancel") && volt_note_id == id) {
		volt_note_clear(1);
	} else if (!strcmp(action, "take") && volt_note_id == id && volt_note_status == 3) {
		volt_note_clear(0);
	} else if (!strcmp(action, "play")) {
		if ([UIApplication sharedApplication].applicationState == UIApplicationStateBackground) return 0;
		volt_note_stop_playing();
		if (!volt_note_activate(AVAudioSessionCategoryPlayback)) return 0;
		NSURL *url = [NSURL fileURLWithPath:[NSString stringWithUTF8String:path]];
		volt_note_player = [[AVAudioPlayer alloc] initWithContentsOfURL:url error:nil];
		if ([volt_note_player play]) return 1;
		volt_note_stop_playing();
		[[AVAudioSession sharedInstance] setActive:NO error:nil];
	} else if (!strcmp(action, "playing")) {
		return volt_note_player.isPlaying ? 1 : 0;
	} else if (!strcmp(action, "stop_playing")) {
		volt_note_stop_playing();
	}
	return 0;
}

#endif
