// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

// iOS transport: NSURLSession (HTTP and WebSocket) through transport_ios.h.
// V's net module does not build for iOS, and the system stack brings the
// platform's trust store and proxy settings. Calls block the calling V worker
// thread; no V code runs on NSURLSession's own threads.
import time

#flag -framework Foundation
#include "@DIR/transport_ios.h"

fn C.volt_ios_http(method &char, url &char, cookie &char, body &u8, body_len int, timeout_seconds int, out &&u8, out_len &int, err_out &&u8) int
fn C.volt_ios_http_preview(url &char, max_bytes int, timeout_seconds int, out &&u8, out_len &int, content_type &&u8, location &&u8, err_out &&u8) int
fn C.volt_ios_resolve_host(host &char, out &&u8) int
fn C.volt_ios_ws_open(url &char) voidptr
fn C.volt_ios_ws_next(handle voidptr, timeout_ms int, out &&u8, out_len &int) int
fn C.volt_ios_ws_send(handle voidptr, text &char)
fn C.volt_ios_ws_close(handle voidptr)
fn C.free(ptr voidptr)

// Results of volt_ios_ws_next.
const ws_frame = 0
const ws_timeout = 1
const ws_closed = 2

fn take_c_string(ptr &u8, len int) string {
	if ptr == unsafe { nil } {
		return ''
	}
	s := unsafe { tos(ptr, len) }.clone()
	C.free(ptr)
	return s
}

fn http_request(method string, url string, cookie string, body string) !HttpResult {
	mut out := &u8(unsafe { nil })
	mut out_len := 0
	mut err_msg := &u8(unsafe { nil })
	status := C.volt_ios_http(&char(method.str), &char(url.str), &char(cookie.str), body.str,
		body.len, http_timeout_seconds(body.len), &out, &out_len, &err_msg)
	text := take_c_string(out, out_len)
	if status <= 0 {
		msg := if err_msg == unsafe { nil } {
			''
		} else {
			take_c_string(err_msg, int(unsafe { C.strlen(&char(err_msg)) }))
		}
		return error(if msg != '' { msg } else { 'request failed' })
	}
	return HttpResult{
		status: status
		body:   text
	}
}

fn c_string_take(ptr &u8) string {
	if ptr == unsafe { nil } {
		return ''
	}
	return take_c_string(ptr, int(unsafe { C.strlen(&char(ptr)) }))
}

// http_get_preview fetches at most max_bytes of a page for a link preview. It
// never follows redirects (the caller checks each hop) and gives up after
// timeout_seconds in total.
fn http_get_preview(url string, max_bytes int, timeout_seconds int) !PreviewHttpResult {
	mut out := &u8(unsafe { nil })
	mut out_len := 0
	mut content_type := &u8(unsafe { nil })
	mut location := &u8(unsafe { nil })
	mut err_msg := &u8(unsafe { nil })
	status := C.volt_ios_http_preview(&char(url.str), max_bytes, timeout_seconds, &out,
		&out_len, &content_type, &location, &err_msg)
	body := take_c_string(out, out_len)
	kind := c_string_take(content_type)
	next := c_string_take(location)
	msg := c_string_take(err_msg)
	if status <= 0 {
		return error(if msg != '' { msg } else { 'request failed' })
	}
	return PreviewHttpResult{
		status:       status
		body:         body
		content_type: kind
		location:     next
	}
}

// resolve_host_ips lists the addresses a host name resolves to, as text.
fn resolve_host_ips(host string) ![]string {
	mut out := &u8(unsafe { nil })
	if C.volt_ios_resolve_host(&char(host.str), &out) != 0 {
		return error('could not resolve ${host}')
	}
	return c_string_take(out).split_into_lines().filter(it != '')
}

fn run_socket(token string, alive fn () bool, on_open fn (), on_frame fn (string)) {
	mut delay := 1
	for alive() {
		url := '${ws_url}/?token=${token}'
		handle := C.volt_ios_ws_open(&char(url.str))
		if handle == unsafe { nil } {
			time.sleep(delay * time.second)
			continue
		}
		mut got_frame := false
		// The reply confirms the handshake even when the chat has no live traffic.
		C.volt_ios_ws_send(handle, c'ping')
		for alive() {
			mut out := &u8(unsafe { nil })
			mut out_len := 0
			state := C.volt_ios_ws_next(handle, ws_ping_seconds * 1000, &out, &out_len)
			if state == ws_closed {
				break
			}
			if state == ws_timeout {
				C.volt_ios_ws_send(handle, c'ping')
				continue
			}
			if state != ws_frame {
				continue
			}
			if !got_frame {
				got_frame = true
				on_open()
			}
			text := take_c_string(out, out_len)
			if text != 'pong' {
				on_frame(text)
			}
		}
		C.volt_ios_ws_close(handle)
		if !alive() {
			break
		}
		if got_frame {
			delay = 1
		}
		time.sleep(delay * time.second)
		delay = if delay < 30 { delay * 2 } else { 30 }
	}
}
