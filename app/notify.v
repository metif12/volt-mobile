// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import sync
import time

// The Android connection service decides which live messages to notify about
// and posts them even while the activity is closed.

// A viewing value of zero means no conversation is open.
const viewing_nothing = 0

const notification_text_max = 400

struct NotifyServer {
	name         string
	is_community bool
}

// Notifier uses the account, visible screen and server list to filter alerts.
@[heap]
struct Notifier {
mut:
	mu       &sync.Mutex = sync.new_mutex()
	user_id  int // 0 while signed out: nothing is notified
	username string
	viewing  int // chat id on screen, or viewing_nothing
	servers  map[int]NotifyServer
	observed map[int]int
}

struct MessageNotification {
	chat_id      int
	server_id    int
	msg_id       int
	sender       string
	conversation string // '' for a direct message
	text         string
	time_ms      i64
}

fn (mut n Notifier) set_user(user_id int, username string) {
	n.mu.lock()
	n.user_id = user_id
	n.username = username
	if user_id == 0 {
		n.servers = map[int]NotifyServer{}
	}
	n.mu.unlock()
}

fn (mut n Notifier) set_viewing(viewing int) {
	n.mu.lock()
	n.viewing = viewing
	n.mu.unlock()
}

fn (mut n Notifier) set_servers(servers []ServerItem) {
	mut m := map[int]NotifyServer{}
	for s in servers {
		m[s.id] = NotifyServer{
			name:         if s.long_name != '' { s.long_name } else { s.name }
			is_community: s.is_community
		}
	}
	n.mu.lock()
	n.servers = m.move()
	n.mu.unlock()
}

// notification decides whether a live message notifies: direct messages and
// group chats always, community channels only when they mention the user.
// A conversation already on screen in the foreground does not notify.
fn (mut n Notifier) notification(raw ApiMsg, item MsgItem, foreground bool) ?MessageNotification {
	n.mu.lock()
	user_id := n.user_id
	username := n.username
	viewing := n.viewing
	server := n.servers[raw.server_id] or {
		// Not listed yet: rather miss a group message than notify every
		// message of a community.
		NotifyServer{
			is_community: true
		}
	}
	n.mu.unlock()
	if user_id == 0 || raw.user_id == user_id || raw.user == username {
		return none
	}
	if raw.is_deleted {
		return none
	}
	if foreground && viewing == raw.chat_id {
		return none
	}
	if !raw.is_dm && server.is_community && !mentions(item.text, username) {
		return none
	}
	return MessageNotification{
		chat_id:      raw.chat_id
		server_id:    raw.server_id
		msg_id:       raw.id
		sender:       raw.user
		conversation: if raw.is_dm { '' } else { server.name }
		text:         notification_text(item.text)
		time_ms:      if raw.time > 0 { raw.time * 1000 } else { time.now().unix_milli() }
	}
}

// mentions reports whether text has `@username`, as the web client
// recognizes mentions: @ and a run of letters, digits, _ and -.
fn mentions(text string, username string) bool {
	if username == '' {
		return false
	}
	name := username.to_lower()
	lower := text.to_lower()
	mut i := 0
	for {
		at := lower.index_after('@', i) or { return false }
		mut end := at + 1
		for end < lower.len && is_mention_char(lower[end]) {
			end++
		}
		if lower[at + 1..end] == name {
			return true
		}
		i = end
	}
	return false
}

fn is_mention_char(c u8) bool {
	return c.is_letter() || c.is_digit() || c == `_` || c == `-`
}

// notification_text keeps a notification to a few lines on one paragraph.
fn notification_text(text string) string {
	flat := sticker_shortcodes(text).replace('\r', '').replace('\n', ' ').trim_space()
	runes := flat.runes()
	if runes.len <= notification_text_max {
		return flat
	}
	return runes[..notification_text_max].string() + '…'
}

// viewing_for reports which conversation is open, for the notifier.
fn viewing_for(a &App) int {
	return match a.screen {
		.chat { a.chat.id }
		else { viewing_nothing }
	}
}

fn (mut n Notifier) set_api_servers(servers []ApiServer) {
	n.set_servers(servers.map(ServerItem{
		id:           it.id
		name:         it.name
		long_name:    it.long_name
		is_community: it.is_community
	}))
}

fn (mut n Notifier) last_observed(chat_id int) int {
	n.mu.lock()
	defer { n.mu.unlock() }
	return n.observed[chat_id]
}

// Include messages suppressed while viewing a chat so a later reconnect
// cannot turn those into alerts after the user leaves the chat.
fn (mut n Notifier) observe(raw ApiMsg) bool {
	n.mu.lock()
	defer { n.mu.unlock() }
	if raw.id <= n.observed[raw.chat_id] {
		return false
	}
	n.observed[raw.chat_id] = raw.id
	return true
}
