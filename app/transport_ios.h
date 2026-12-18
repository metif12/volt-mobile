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
#include <arpa/inet.h>
#include <netdb.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>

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

// ── Link previews ─────────────────────────────────────────────────

// VoltPreviewFetch collects at most `limit` bytes of one response, refuses
// redirects (the caller checks each hop) and skips bodies that are not HTML.
@interface VoltPreviewFetch : NSObject <NSURLSessionDataDelegate> {
@public
	NSMutableData *data;
	NSUInteger limit;
	NSInteger status;
	NSString *contentType;
	NSString *location;
	NSString *failure;
	BOOL stopped;
	dispatch_semaphore_t done;
}
@end

@implementation VoltPreviewFetch
- (void)dealloc {
	[data release];
	[contentType release];
	[location release];
	[failure release];
	dispatch_release(done);
	[super dealloc];
}

- (void)keepResponse:(NSURLResponse *)response {
	if (![response isKindOfClass:[NSHTTPURLResponse class]]) {
		return;
	}
	NSHTTPURLResponse *http = (NSHTTPURLResponse *)response;
	status = [http statusCode];
	NSString *type = [[http allHeaderFields] objectForKey:@"Content-Type"];
	NSString *loc = [[http allHeaderFields] objectForKey:@"Location"];
	[contentType release];
	contentType = [(type != nil ? type : @"") copy];
	[location release];
	location = [(loc != nil ? loc : @"") copy];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
		willPerformHTTPRedirection:(NSHTTPURLResponse *)response
		newRequest:(NSURLRequest *)request
		completionHandler:(void (^)(NSURLRequest *))completionHandler {
	[self keepResponse:response];
	completionHandler(nil);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task
		didReceiveResponse:(NSURLResponse *)response
		completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
	[self keepResponse:response];
	NSString *mime = [[response MIMEType] lowercaseString];
	BOOL html = mime == nil || [mime isEqualToString:@"text/html"]
		|| [mime isEqualToString:@"application/xhtml+xml"];
	if (status != 200 || !html) {
		stopped = YES;
		completionHandler(NSURLSessionResponseCancel);
		return;
	}
	completionHandler(NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task
		didReceiveData:(NSData *)chunk {
	if (stopped) {
		return;
	}
	NSUInteger room = limit > [data length] ? limit - [data length] : 0;
	if ([chunk length] < room) {
		[data appendData:chunk];
		return;
	}
	[data appendBytes:[chunk bytes] length:room];
	stopped = YES;
	[task cancel];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
		didCompleteWithError:(NSError *)error {
	if (error != nil && !stopped) {
		[failure release];
		failure = [[error localizedDescription] copy];
	}
	dispatch_semaphore_signal(done);
}
@end

// volt_ios_http_preview GETs at most max_bytes of url without following
// redirects, within timeout_seconds in total. It returns the HTTP status, or 0
// with *err_out set; the malloc'ed outputs are the caller's to free.
static int volt_ios_http_preview(const char *url, int max_bytes, int timeout_seconds,
		unsigned char **out, int *out_len, unsigned char **content_type,
		unsigned char **location, unsigned char **err_out) {
	*out = NULL;
	*out_len = 0;
	*content_type = NULL;
	*location = NULL;
	*err_out = NULL;
	int status = 0;
	@autoreleasepool {
		NSURL *nsurl = [NSURL URLWithString:[NSString stringWithUTF8String:url]];
		if (nsurl == nil) {
			*err_out = volt_ios_copy_string(@"bad URL");
			return 0;
		}
		NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:nsurl];
		req.HTTPShouldHandleCookies = NO;
		req.timeoutInterval = timeout_seconds;
		[req setValue:@"text/html,application/xhtml+xml;q=0.9,*/*;q=0.1" forHTTPHeaderField:@"Accept"];
		VoltPreviewFetch *fetch = [[VoltPreviewFetch alloc] init];
		fetch->data = [[NSMutableData alloc] init];
		fetch->limit = (NSUInteger)max_bytes;
		fetch->done = dispatch_semaphore_create(0);
		NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
		config.HTTPShouldSetCookies = NO;
		config.HTTPCookieAcceptPolicy = NSHTTPCookieAcceptPolicyNever;
		config.timeoutIntervalForResource = timeout_seconds;
		// The session keeps its delegate until it is invalidated below.
		NSURLSession *session = [NSURLSession sessionWithConfiguration:config delegate:fetch
			delegateQueue:nil];
		NSURLSessionDataTask *task = [session dataTaskWithRequest:req];
		[task resume];
		if (dispatch_semaphore_wait(fetch->done,
				dispatch_time(DISPATCH_TIME_NOW, (int64_t)timeout_seconds * NSEC_PER_SEC)) != 0) {
			[task cancel];
			dispatch_semaphore_wait(fetch->done, DISPATCH_TIME_FOREVER);
			if (fetch->failure == nil) {
				fetch->failure = [@"timed out" copy];
			}
		}
		[session finishTasksAndInvalidate];
		if (fetch->failure != nil) {
			*err_out = volt_ios_copy_string(fetch->failure);
		} else {
			status = (int)fetch->status;
			*out = volt_ios_copy_bytes([fetch->data bytes], [fetch->data length]);
			*out_len = (int)[fetch->data length];
			*content_type = volt_ios_copy_string(fetch->contentType != nil ? fetch->contentType : @"");
			*location = volt_ios_copy_string(fetch->location != nil ? fetch->location : @"");
		}
		[fetch release];
	}
	return status;
}

// volt_ios_resolve_host writes the addresses host resolves to, one per line,
// into a malloc'ed string. It returns 0 on success.
static int volt_ios_resolve_host(const char *host, unsigned char **out) {
	*out = NULL;
	struct addrinfo hints;
	memset(&hints, 0, sizeof(hints));
	hints.ai_family = AF_UNSPEC;
	hints.ai_socktype = SOCK_STREAM;
	struct addrinfo *res = NULL;
	if (getaddrinfo(host, "443", &hints, &res) != 0 || res == NULL) {
		return -1;
	}
	NSMutableString *lines = [NSMutableString string];
	for (struct addrinfo *ai = res; ai != NULL; ai = ai->ai_next) {
		char buf[INET6_ADDRSTRLEN];
		const void *addr = NULL;
		if (ai->ai_family == AF_INET) {
			addr = &((struct sockaddr_in *)ai->ai_addr)->sin_addr;
		} else if (ai->ai_family == AF_INET6) {
			addr = &((struct sockaddr_in6 *)ai->ai_addr)->sin6_addr;
		} else {
			continue;
		}
		if (inet_ntop(ai->ai_family, addr, buf, sizeof(buf)) != NULL) {
			[lines appendFormat:@"%s\n", buf];
		}
	}
	freeaddrinfo(res);
	*out = volt_ios_copy_string(lines);
	return 0;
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
