// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import os
import time
import x.json2

fn C.volt_android_connection_alive(generation int) int
fn C.volt_android_service_viewing() int
fn C.volt_android_deliver_socket_frame(generation int, frame &u8, size int, call_id &char, caller &char, kind int, expires_at i64)
fn C.volt_android_next_socket_frame(session int, size &int) &char
fn C.volt_android_notify(generation int, user_id int, chat_id int, server_id int, msg_id int, sender &char, conversation &char, text &char, time_ms i64) int

// ConnectionService runs in its own process, including during a sticky
// restart. Its socket and notification worker have no activity dependency.
@[export: 'volt_connection_start']
fn start_android_connection(path &char, generation int) int {
	session_path := unsafe { cstring_to_vstring(path) }
	s := load_session_file(session_path) or { return 0 }
	api := Api{ token: s.token }
	alive := fn [generation] () bool {
		return C.volt_android_connection_alive(generation) != 0
	}
	messages := chan ApiMsg{cap: 64}
	requests := chan bool{cap: 1}
	mut notifier := &Notifier{}
	notifier.set_user(s.user_id, s.username)
	since := notification_recovery_start(os.file_last_mod_unix(session_path), time.now().unix())
	recovery := spawn recover_notifications(api, since, alive, requests, messages, mut notifier)
	dir := os.dir(session_path)
	spawn android_message_notifications(s, api, dir, generation, alive, messages, mut notifier)
	spawn fn [api, generation, alive, messages, requests, recovery] () {
		run_socket(api.token, alive, fn [generation, requests] () {
			request_notification_recovery(requests)
			deliver_android_frame(generation, '', VoiceSignal{}, 0)
		}, fn [generation, alive, messages, requests] (frame string) {
			if !alive() {
				return
			}
			if signal := parse_voice_signal(frame) {
				match signal.call_type {
					'ring' {
						ring := VoiceSignal{
							...signal
							expires_at: time.now().unix_milli() + voice_ring_seconds * 1000
						}
						deliver_android_frame(generation, json2.encode(ring), ring, 1)
					}
					'hangup' {
						deliver_android_frame(generation, frame, signal, 2)
					}
					else {
						deliver_android_frame(generation, frame, VoiceSignal{}, 0)
					}
				}
				return
			}
			deliver_android_frame(generation, frame, VoiceSignal{}, 0)
			if raw := parse_live_message(frame) {
				// Chat decryption can take a network round trip. Keep call
				// signaling and WebSocket heartbeats independent of it.
				select {
					messages <- raw {
					}
					else {
						request_notification_recovery(requests)
					}
				}
			}
		})
		requests.close()
		recovery.wait()
		messages.close()
	}()
	return 1
}

fn deliver_android_frame(generation int, frame string, signal VoiceSignal, kind int) {
	C.volt_android_deliver_socket_frame(generation, frame.str, frame.len, &char(signal.call_id.str),
		&char(signal.from_username.str), kind, signal.expires_at)
}

fn android_message_notifications(s Session, api Api, dir string, generation int, alive fn () bool, messages chan ApiMsg, mut notifier Notifier) {
	mut crypto := Crypto{
		api:     api
		user_id: s.user_id
		keys:    &KeyCache{}
	}
	mut servers_checked := i64(0)
	for alive() {
		raw := <-messages or { break }
		if raw.id <= notifier.last_observed(raw.chat_id) {
			continue
		}
		viewing := C.volt_android_service_viewing()
		if viewing == raw.chat_id || raw.user_id == s.user_id || raw.user == s.username {
			notifier.observe(raw)
			continue
		}
		if !raw.is_dm && time.now().unix() - servers_checked >= 60 {
			if servers := api.servers() {
				notifier.set_api_servers(servers)
				servers_checked = time.now().unix()
			}
		}
		if !crypto.key.is_valid() && is_encrypted_text(raw.text) {
			if enc := api.encryption_me() {
				if key := unlock_private_key(enc.enc_private_key, s.wrap_key_bytes()) {
					crypto = Crypto{
						...crypto
						key: key
					}
				}
			}
		}
		msg := crypto.decrypt_item(raw, mut map[string]bool{})
		notifier.set_viewing(C.volt_android_service_viewing())
		if alive() {
			if note := notifier.notification(raw, msg, true) {
				text := if msg.file.id > 0 || msg.decrypt_failed {
					language := effective_interface_language(load_interface_language(dir))
					notification_text(display_message_text(msg, language))
				} else {
					note.text
				}
				if C.volt_android_notify(generation, s.user_id, note.chat_id, note.server_id, note.msg_id,
					&char(note.sender.str), &char(note.conversation.str), &char(text.str),
					note.time_ms) == 0 {
					// Leave failed posts eligible for the next unread check.
					continue
				}
			}
			notifier.observe(raw)
		}
	}
}

fn read_android_socket(session int, alive fn () bool, on_open fn (), on_frame fn (string)) {
	for alive() {
		mut size := 0
		frame := C.volt_android_next_socket_frame(session, &size)
		if frame == unsafe { nil } {
			continue
		}
		defer {
			C.volt_android_free_buffer(frame)
		}
		if !alive() {
			return
		}
		if size == 0 {
			on_open()
		} else {
			on_frame(unsafe { tos_clone(frame) })
		}
	}
}
