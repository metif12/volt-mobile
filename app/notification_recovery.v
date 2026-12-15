// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import time

// Recover recent unread messages across process death, but never reach
// back before the current login or replay an entire old inbox.
fn notification_recovery_start(login_time i64, now i64) i64 {
	earliest := now - 3600
	return if login_time > earliest && login_time <= now { login_time } else { earliest }
}

struct NotificationSnapshot {
	servers   []ApiServer
	all_chats []ApiChat
}

fn request_notification_recovery(requests chan bool) {
	// One pending snapshot covers every gap before it starts.
	select {
		requests <- true {
		}
		else {
		}
	}
}

// History is oldest first. Anchor the unread count to the snapshot's
// last id, since new live messages can arrive between the two requests.
fn missed_notifications(chat ApiChat, page []ApiMsg, since i64, seen int) []ApiMsg {
	mut remaining := chat.nr_unread
	mut missed := []ApiMsg{}
	for i := page.len - 1; i >= 0 && remaining > 0; i-- {
		m := page[i]
		if m.chat_id != chat.id || m.id > chat.last_msg_id || m.is_deleted || m.thread_id != 0 {
			continue
		}
		remaining--
		if m.id <= seen || m.time < since || m.user == '' {
			continue
		}
		// Unlike socket frames, history rows lack routing metadata.
		missed << ApiMsg{
			...m
			is_dm:     chat.user1_id != 0 || chat.user2_id != 0
			server_id: chat.server_id
		}
	}
	missed.reverse_in_place()
	return missed
}

// Keep REST reads off both the socket and the live notification worker.
fn recover_notifications(api Api, since i64, alive fn () bool, requests chan bool, messages chan ApiMsg, mut notifier Notifier) {
	// A half-open socket may never call on_open again. Check shortly after startup
	// even if the first connection fails, and retry independently of it.
	mut delay := 5 * time.second
	for alive() {
		select {
			_ := <-requests {
			}
			delay {
			}
		}
		delay = 2 * time.minute
		if !alive() {
			return
		}
		snapshot := api.get[NotificationSnapshot]('/allchats') or {
			// Keep direct messages working if the aggregate endpoint fails.
			dms := api.dm_chats() or { continue }
			NotificationSnapshot{ all_chats: dms }
		}
		if snapshot.servers.len > 0 {
			notifier.set_api_servers(snapshot.servers)
		}
		for chat in snapshot.all_chats {
			if !alive() {
				return
			}
			if chat.nr_unread <= 0 || chat.last_message_time < since
				|| chat.last_msg_id <= notifier.last_observed(chat.id) {
				continue
			}
			page := api.messages(chat.id, 0, false) or { continue }
			for raw in missed_notifications(chat, page, since, notifier.last_observed(chat.id)) {
				for alive() {
					select {
						messages <- raw {
							break
						}
						time.second {
						}
					}
				}
			}
		}
	}
}
