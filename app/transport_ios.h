// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

// NSURLSession transport for Volt on iOS (see transport_ios.v). Compiled as
// Objective-C with manual reference counting, as the iOS build script does.
// Every function blocks its calling thread, a V worker; NSURLSession's
// callbacks only touch Objective-C objects and wake that thread.
#ifndef VOLT_TRANSPORT_IOS_H
#define VOLT_TRANSPORT_IOS_H

#import <Foundation/Foundation.h>
#include <stdlib.h>
#include <string.h>

static unsigned char *volt_ios_copy_bytes(const void *bytes, size_t len) {
	unsigned char *p = (unsigned char *)malloc(len + 1);
	if (len > 0) {
		memcpy(p, bytes, len);
	}
	p[len] = 0;
	return p;
}

static unsigned char *volt_ios_copy_string(NSString *s) {
	const char *utf = [s UTF8String];
	return volt_ios_copy_bytes(utf, strlen(utf));
}

// One session for the app: no cookie jar (the token goes in the header) and
// no cache.
static NSURLSession *volt_ios_session(void) {
	static NSURLSession *session = nil;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
		config.HTTPShouldSetCookies = NO;
		config.HTTPCookieAcceptPolicy = NSHTTPCookieAcceptPolicyNever;
		config.timeoutIntervalForRequest = 30;
		session = [[NSURLSession sessionWithConfiguration:config] retain];
	});
	return session;
}

// volt_ios_http performs one request and returns its HTTP status, or 0 with
// *err_out set. *out and *err_out are malloc'ed; the caller frees them.
static int volt_ios_http(const char *method, const char *url, const char *cookie,
		const unsigned char *body, int body_len, int timeout_seconds, unsigned char **out,
		int *out_len, unsigned char **err_out) {
	*out = NULL;
	*out_len = 0;
	*err_out = NULL;
	int status = 0;
	@autoreleasepool {
		NSURL *nsurl = [NSURL URLWithString:[NSString stringWithUTF8String:url]];
		if (nsurl == nil) {
			*err_out = volt_ios_copy_string(@"bad URL");
			return 0;
		}
		NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:nsurl];
		req.HTTPMethod = [NSString stringWithUTF8String:method];
		req.HTTPShouldHandleCookies = NO;
		req.timeoutInterval = timeout_seconds;
		if (cookie != NULL && cookie[0] != 0) {
			[req setValue:[NSString stringWithUTF8String:cookie] forHTTPHeaderField:@"Cookie"];
		}
		if (body_len > 0) {
			req.HTTPBody = [NSData dataWithBytes:body length:(NSUInteger)body_len];
			[req setValue:@"application/json; charset=utf-8" forHTTPHeaderField:@"Content-Type"];
		}
		__block NSData *data = nil;
		__block NSInteger code = 0;
		__block NSString *failure = nil;
		dispatch_semaphore_t done = dispatch_semaphore_create(0);
		NSURLSessionDataTask *task = [volt_ios_session() dataTaskWithRequest:req
			completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
				if (e != nil) {
					failure = [[e localizedDescription] copy];
				} else {
					data = [d retain];
					if ([r isKindOfClass:[NSHTTPURLResponse class]]) {
						code = [(NSHTTPURLResponse *)r statusCode];
					}
				}
				dispatch_semaphore_signal(done);
			}];
		[task resume];
		dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
		dispatch_release(done);
		if (failure != nil) {
			*err_out = volt_ios_copy_string(failure);
			[failure release];
		} else {
			status = (int)code;
			if (data != nil) {
				*out = volt_ios_copy_bytes([data bytes], [data length]);
				*out_len = (int)[data length];
				[data release];
			}
		}
	}
	return status;
}

// ── WebSocket ─────────────────────────────────────────────────────

@interface VoltWebSocket : NSObject {
@public
	NSURLSessionWebSocketTask *task;
	NSMutableArray *frames;
	BOOL closed;
	dispatch_semaphore_t signal;
}
@end

@implementation VoltWebSocket
- (void)dealloc {
	[task release];
	[frames release];
	dispatch_release(signal);
	[super dealloc];
}
@end

static void volt_ios_ws_receive(VoltWebSocket *ws) {
	[ws retain];
	[ws->task receiveMessageWithCompletionHandler:^(NSURLSessionWebSocketMessage *msg, NSError *error) {
		if (error != nil || msg == nil) {
			@synchronized(ws) {
				ws->closed = YES;
			}
			dispatch_semaphore_signal(ws->signal);
			[ws release];
			return;
		}
		NSString *text = msg.type == NSURLSessionWebSocketMessageTypeString
			? msg.string
			: [[[NSString alloc] initWithData:msg.data encoding:NSUTF8StringEncoding] autorelease];
		if (text != nil) {
			@synchronized(ws) {
				[ws->frames addObject:text];
			}
			dispatch_semaphore_signal(ws->signal);
		}
		volt_ios_ws_receive(ws);
		[ws release];
	}];
}

static void *volt_ios_ws_open(const char *url) {
	@autoreleasepool {
		NSURL *nsurl = [NSURL URLWithString:[NSString stringWithUTF8String:url]];
		if (nsurl == nil) {
			return NULL;
		}
		VoltWebSocket *ws = [[VoltWebSocket alloc] init];
		ws->task = [[volt_ios_session() webSocketTaskWithURL:nsurl] retain];
		ws->frames = [[NSMutableArray alloc] init];
		ws->signal = dispatch_semaphore_create(0);
		[ws->task resume];
		volt_ios_ws_receive(ws);
		return ws;
	}
}

// volt_ios_ws_next waits up to timeout_ms for a frame: 0 with *out set
// (malloc'ed), 1 on timeout, 2 once the socket has closed.
static int volt_ios_ws_next(void *handle, int timeout_ms, unsigned char **out, int *out_len) {
	VoltWebSocket *ws = (VoltWebSocket *)handle;
	*out = NULL;
	*out_len = 0;
	dispatch_semaphore_wait(ws->signal,
		dispatch_time(DISPATCH_TIME_NOW, (int64_t)timeout_ms * NSEC_PER_MSEC));
	@autoreleasepool {
		@synchronized(ws) {
			if ([ws->frames count] > 0) {
				NSString *text = [ws->frames objectAtIndex:0];
				const char *utf = [text UTF8String];
				*out_len = (int)strlen(utf);
				*out = volt_ios_copy_bytes(utf, (size_t)*out_len);
				[ws->frames removeObjectAtIndex:0];
				return 0;
			}
			if (ws->closed) {
				// Keep reporting closed to later calls.
				dispatch_semaphore_signal(ws->signal);
				return 2;
			}
		}
	}
	return 1;
}

static void volt_ios_ws_send(void *handle, const char *text) {
	VoltWebSocket *ws = (VoltWebSocket *)handle;
	@autoreleasepool {
		NSURLSessionWebSocketMessage *msg = [[NSURLSessionWebSocketMessage alloc]
			initWithString:[NSString stringWithUTF8String:text]];
		[ws->task sendMessage:msg completionHandler:^(NSError *error) {
			(void)error;
		}];
		[msg release];
	}
}

static void volt_ios_ws_close(void *handle) {
	VoltWebSocket *ws = (VoltWebSocket *)handle;
	[ws->task cancelWithCloseCode:NSURLSessionWebSocketCloseCodeNormalClosure reason:nil];
	[ws release];
}

#endif
