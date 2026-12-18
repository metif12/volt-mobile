// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

// Android and desktop transport: V's net.http and net.websocket over mbedtls.
// iOS has its own (transport_ios.v), since V's net module does not build there.
import log
import net
import net.http
import net.websocket
import time

// Phones have no CA bundle file for mbedtls, so HTTPS verifies against the
// roots app.volt.im chains to.
const ca_roots = $embed_file('isrg_roots.pem').to_string().split_into_lines().filter(!it.starts_with('#')).join('\n')

fn http_request(method string, url string, cookie string, body string) !HttpResult {
	mut header := http.new_header()
	if cookie != '' {
		header.add(.cookie, cookie)
	}
	if body != '' {
		header.add(.content_type, 'application/json; charset=utf-8')
	}
	timeout := http_timeout_seconds(body.len) * time.second
	mut config := http.FetchConfig{
		url:           url
		method:        http.method_from_str(method)
		header:        header
		data:          body
		read_timeout:  timeout
		write_timeout: timeout
	}
	if url.starts_with('https://') {
		config = http.FetchConfig{
			...config
			verify:                 ca_roots
			in_memory_verification: true
			validate:               true
		}
	}
	resp := http.fetch(config)!
	return HttpResult{
		status: resp.status_code
		body:   resp.body
	}
}

// http_get_preview fetches at most max_bytes of a page for a link preview. It
// never follows redirects (the caller checks each hop) and gives up after
// timeout_seconds in total, not per read.
fn http_get_preview(url string, max_bytes int, timeout_seconds int) !PreviewHttpResult {
	timeout := timeout_seconds * time.second
	deadline := time.now().add(timeout)
	mut header := http.new_header()
	header.add(.accept, 'text/html,application/xhtml+xml;q=0.9,*/*;q=0.1')
	resp := http.fetch(http.FetchConfig{
		url:                          url
		method:                       .get
		header:                       header
		user_agent:                   'Volt link preview'
		read_timeout:                 timeout
		write_timeout:                timeout
		verify:                       ca_roots
		in_memory_verification:       true
		validate:                     true
		allow_redirect:               false
		max_retries:                  0
		stop_copying_limit:           max_bytes
		stop_receiving_limit:         max_bytes
		max_total_decompressed_bytes: 4 * i64(max_bytes)
		on_progress_body:             fn [deadline] (_ &http.Request, _ []u8, _ u64, _ u64, _ int) ! {
			if time.now() > deadline {
				return error('link preview timed out')
			}
		}
	})!
	body := if resp.body.len > max_bytes { resp.body[..max_bytes] } else { resp.body }
	return PreviewHttpResult{
		status:       resp.status_code
		body:         body
		content_type: resp.header.get(.content_type) or { '' }
		location:     resp.header.get(.location) or { '' }
	}
}

// resolve_host_ips lists the addresses a host name resolves to, as text.
fn resolve_host_ips(host string) ![]string {
	addrs := net.resolve_addrs('${host}:443', .unspec, .tcp)!
	mut ips := []string{}
	for addr in addrs {
		text := addr.str()
		ip := if text.starts_with('[') {
			text.all_after('[').all_before(']')
		} else {
			text.all_before_last(':')
		}
		ips << ip.all_before('%')
	}
	return ips
}

fn run_socket(token string, alive fn () bool, on_open fn (), on_frame fn (string)) {
	mut delay := 1
	for alive() {
		// The socket's own logger would print the URL, token included.
		mut quiet := log.new_thread_safe_log()
		quiet.set_level(.disabled)
		mut ws := websocket.new_client('${ws_url}/?token=${token}',
			read_timeout: ws_ping_seconds * 3 * time.second
			logger:       quiet
		) or {
			time.sleep(delay * time.second)
			continue
		}
		ws.on_message(fn [on_frame] (mut c websocket.Client, msg &websocket.Message) ! {
			if msg.opcode == .text_frame {
				text := msg.payload.bytestr()
				if text != 'pong' {
					on_frame(text)
				}
			}
		})
		if _ := ws.connect() {
			delay = 1
			stop_ping := chan bool{cap: 1}
			pinger := spawn fn [mut ws, alive, stop_ping] () {
				for alive() && ws.get_state() == .open {
					select {
						_ := <-stop_ping {
							return
						}
						ws_ping_seconds * time.second {
						}
					}
					if !alive() {
						break
					}
					ws.write_string('ping') or { break }
				}
				if !alive() {
					ws.close(1000, 'bye') or {}
				}
			}()
			on_open()
			ws.listen() or {}
			stop_ping <- true
			pinger.wait()
		}
		ws.dispose()
		if !alive() {
			break
		}
		time.sleep(delay * time.second)
		delay = if delay < 30 { delay * 2 } else { 30 }
	}
}
