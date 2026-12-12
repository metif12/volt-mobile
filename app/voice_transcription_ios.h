// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

#ifndef VOLT_VOICE_TRANSCRIPTION_IOS_H
#define VOLT_VOICE_TRANSCRIPTION_IOS_H

#import <AVFoundation/AVFoundation.h>
#import <Speech/Speech.h>
#include <math.h>

static int volt_speech_id;
static AVAudioFile *volt_speech_file;
static SFSpeechRecognizer *volt_speech_recognizer;
static SFSpeechRecognitionTask *volt_speech_task;
static NSMutableString *volt_speech_text;
static void (*volt_speech_result)(int, int, const char *);

static void volt_ios_cancel_transcription(int id) {
	if (volt_speech_id != id) return;
	volt_speech_id = 0;
	[volt_speech_task cancel];
	[volt_speech_task release];
	[volt_speech_file release];
	[volt_speech_recognizer release];
	[volt_speech_text release];
	volt_speech_task = nil;
	volt_speech_file = nil;
	volt_speech_recognizer = nil;
	volt_speech_text = nil;
}

static void volt_speech_complete(int id, int status) {
	NSString *text = status == 1 ? [[volt_speech_text copy] autorelease] : @"";
	volt_ios_cancel_transcription(id);
	volt_speech_result(id, status, text.UTF8String);
}

static void volt_speech_next_chunk(int id) {
	// Keep each request below the Speech framework's one-minute limit.
	const AVAudioFramePosition chunk = 30 * 16000;
	const AVAudioFramePosition remaining = volt_speech_file.length - volt_speech_file.framePosition;
	if (remaining <= 0) {
		volt_speech_complete(id, 1);
		return;
	}
	const AVAudioFrameCount frames = (AVAudioFrameCount)(remaining < chunk ? remaining : chunk);
	AVAudioPCMBuffer *audio = [[[AVAudioPCMBuffer alloc] initWithPCMFormat:volt_speech_file.processingFormat
		frameCapacity:frames] autorelease];
	if (!audio || ![volt_speech_file readIntoBuffer:audio frameCount:frames error:NULL] || audio.frameLength == 0) {
		volt_speech_complete(id, 0);
		return;
	}
	const float *samples = audio.floatChannelData ? audio.floatChannelData[0] : NULL;
	BOOL audible = samples == NULL;
	for (AVAudioFrameCount i = 0; samples && i < audio.frameLength && !audible; i++) {
		audible = fabsf(samples[i]) > 0.001f;
	}
	if (!audible) {
		volt_speech_next_chunk(id);
		return;
	}
	SFSpeechAudioBufferRecognitionRequest *request = [[[SFSpeechAudioBufferRecognitionRequest alloc] init] autorelease];
	request.requiresOnDeviceRecognition = YES;
	request.shouldReportPartialResults = NO;
	request.taskHint = SFSpeechRecognitionTaskHintDictation;
	AVAudioFramePosition position = volt_speech_file.framePosition;
	volt_speech_task = [[volt_speech_recognizer recognitionTaskWithRequest:request
		resultHandler:^(SFSpeechRecognitionResult *result, NSError *error) {
			if (!error && !result.isFinal) return;
			dispatch_async(dispatch_get_main_queue(), ^{
				if (volt_speech_id != id || volt_speech_file.framePosition != position) return;
				[volt_speech_task release];
				volt_speech_task = nil;
				if (!result.isFinal) {
					volt_speech_complete(id, 0);
					return;
				}
				NSString *sentence = result.bestTranscription.formattedString;
				if (sentence.length) {
					if (volt_speech_text.length) [volt_speech_text appendString:@" "];
					[volt_speech_text appendString:sentence];
				}
				volt_speech_next_chunk(id);
			});
		}] retain];
	[request appendAudioPCMBuffer:audio];
	[request endAudio];
}

static void volt_ios_start_transcription(int id, const char *path, void (*callback)(int, int, const char *)) {
	volt_ios_cancel_transcription(volt_speech_id);
	volt_speech_id = id;
	volt_speech_result = callback;
	volt_speech_recognizer = [[SFSpeechRecognizer alloc] init];
	if (!volt_speech_recognizer.supportsOnDeviceRecognition) {
		volt_speech_complete(id, -2);
		return;
	}
	NSURL *url = [NSURL fileURLWithPath:[NSString stringWithUTF8String:path]];
	[SFSpeechRecognizer requestAuthorization:^(SFSpeechRecognizerAuthorizationStatus status) {
		dispatch_async(dispatch_get_main_queue(), ^{
			if (volt_speech_id != id) return;
			if (status != SFSpeechRecognizerAuthorizationStatusAuthorized) {
				volt_speech_complete(id, -1);
				return;
			}
			volt_speech_file = [[AVAudioFile alloc] initForReading:url error:NULL];
			if (!volt_speech_file) {
				volt_speech_complete(id, 0);
				return;
			}
			volt_speech_text = [[NSMutableString alloc] init];
			volt_speech_next_chunk(id);
		});
	}];
}

#endif
