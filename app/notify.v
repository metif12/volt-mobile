module main

import sync
import time

// Message notifications. The socket thread decides for each live message
// whether to notify, so this works while no frames are built: in the
// background, or after Android closed the window while ConnectionService kept
// the process alive. Android posts them (VActivity.notifyMessage); the other
// platforms have no notifications yet.

// Viewing values besides a chat id: what is on screen when no chat is.
const viewing_nothing = 0
const viewing_lists = -1

const notification_text_max = 400

struct NotifyServer {
	name         string
	is_community bool
}

// Notifier is what the socket thread reads to decide; the UI thread keeps it
// current.
@[heap]
struct Notifier {
mut:
	mu       &sync.Mutex = sync.new_mutex()
	user_id  int // 0 while signed out: nothing is notified
	username string
	viewing  int // chat id on screen, viewing_lists or viewing_nothing
	servers  map[int]NotifyServer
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
// Nothing notifies while the app is in the foreground showing that chat or
// the chat lists, which show it already.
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
	if foreground && (viewing == raw.chat_id || viewing == viewing_lists) {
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
	flat := text.replace('\r', '').replace('\n', ' ').trim_space()
	runes := flat.runes()
	if runes.len <= notification_text_max {
		return flat
	}
	return runes[..notification_text_max].string() + '…'
}

// viewing_for reports what the screen shows, for the notifier.
fn viewing_for(a &App) int {
	return match a.screen {
		.chat { a.chat.id }
		.home { viewing_lists }
		else { viewing_nothing }
	}
}
