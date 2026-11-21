module main

import encoding.hex
import rand
import sync
import time
import x.json2
import ui2

enum Screen {
	login
	unlock
	home
	chat
	settings
}

enum HomeTab {
	direct
	servers
}

struct ChatItem {
	id                int
	server_id         int
	name              string
	nr_unread         int
	last_msg_time     int
	is_partner_online bool
	bridged           bool
	// DMs and group chats, where pasted images disappear from the server once
	// every member has a copy. Community channels have no fixed audience.
	private bool
}

fn chat_item(c ApiChat, private bool) ChatItem {
	return ChatItem{
		id:                c.id
		server_id:         c.server_id
		name:              c.name
		nr_unread:         c.nr_unread
		last_msg_time:     c.last_msg_time
		is_partner_online: c.is_partner_online
		bridged:           c.discord_bridge_id != '' || c.tg_bridge_id != ''
		private:           private
	}
}

struct ServerItem {
	id           int
	name         string
	long_name    string
	nr_unread    int
	is_community bool
}

struct MsgItem {
	id      int
	user    string
	user_id int
	time    i64
	chat_id int
	text    string   // decrypted, ready to show
	file    FileInfo // set (id > 0) for a file message
}

// KeyCache holds unwrapped chat keys by "chat:epoch". Workers share it.
@[heap]
struct KeyCache {
mut:
	mu   &sync.Mutex = sync.new_mutex()
	keys map[string][]u8
}

fn (mut kc KeyCache) get(id string) ?[]u8 {
	kc.mu.lock()
	defer {
		kc.mu.unlock()
	}
	return kc.keys[id] or { return none }
}

fn (mut kc KeyCache) set(id string, key []u8) {
	kc.mu.lock()
	kc.keys[id] = key
	kc.mu.unlock()
}

fn (mut kc KeyCache) clear() {
	kc.mu.lock()
	kc.keys.clear()
	kc.mu.unlock()
}

// Crypto is what a worker needs to read and write a session's messages.
struct Crypto {
	api     Api
	key     RsaKey
	user_id int
mut:
	keys &KeyCache
}

@[heap]
struct App {
mut:
	started bool
	screen  Screen = .login
	tab     HomeTab
	busy    bool
	status  string
	// Bumped on logout so results of the old session's workers are dropped.
	session_gen int
	// Session
	api         Api
	username    string
	user_id     int
	private_key RsaKey
	wrap_key    []u8
	pending_enc EncryptionMe // Waiting for the separate encryption key.
	keys        &KeyCache = &KeyCache{}
	// Data
	dms           []ChatItem
	servers       []ServerItem
	server        ServerItem // Open in the servers tab; id 0 lists servers.
	channels      []ChatItem
	chat          ChatItem
	msgs          []MsgItem
	has_more      bool
	loading_older bool
	sending       int
	scroll_bottom int // Builds that should pin the transcript to its end.
	keep_offset   f64 // Height added above the transcript by a history load.
	scroll_target f64
	scroll_builds int
	// A new transcript id when history first arrives: ui2 opens a new scroll
	// view at its end in the same frame, with no jump from the top.
	transcript_gen int
	// Images by image_key: what each shows and whether its copy was acked.
	images        map[string]ImageState
	image_queue   []ImageJob
	image_workers int
	clip_image    bool // The clipboard holds an image, as last checked.
	clip_checked  i64  // When, in ms; checking is an IPC call on phones.
	// Notifications
	notifier     &Notifier = &Notifier{}
	viewing      int             // Last told to the notifier.
	pending_open OpenChatRequest // A tapped notification's chat, until it can open.
	home_loaded  bool
	// Platform
	keyboard_field string
	back_enabled   bool
	bottom_inset   f64 // Keyboard or home indicator height last laid out.
	// Results from workers, applied on the UI thread at the next build.
	inbox_mu &sync.Mutex = sync.new_mutex()
	inbox    []fn ()
}

const app_state = &App{}

fn app() &App {
	return unsafe { app_state }
}

// post hands a worker's result to the UI thread. Results that arrive after
// the session they belong to has ended are dropped.
fn post(gen int, f fn (mut a App)) {
	mut a := app()
	a.inbox_mu.lock()
	a.inbox << fn [gen, f] () {
		mut a := app()
		if a.session_gen == gen {
			f(mut a)
		}
	}
	a.inbox_mu.unlock()
	ui2.request_refresh()
}

fn drain_inbox(mut a App) {
	a.inbox_mu.lock()
	items := a.inbox.clone()
	a.inbox.clear()
	a.inbox_mu.unlock()
	for f in items {
		f()
	}
}

fn (a &App) crypto() Crypto {
	return Crypto{
		api:     a.api
		key:     a.private_key
		user_id: a.user_id
		keys:    a.keys
	}
}

// ── Session ───────────────────────────────────────────────────────

fn start(mut a App) {
	a.started = true
	platform_init()
	s := load_session() or { return }
	wrap := s.wrap_key_bytes()
	if wrap.len != 32 {
		return
	}
	a.api = Api{
		token: s.token
	}
	a.username = s.username
	a.user_id = s.user_id
	a.wrap_key = wrap
	a.screen = .home
	resume_session(mut a)
}

fn resume_session(mut a App) {
	a.busy = true
	a.status = 'Connecting…'
	gen := a.session_gen
	api := a.api
	wrap := a.wrap_key
	spawn fn [gen, api, wrap] () {
		enc := api.encryption_me() or {
			msg := err.msg()
			post(gen, fn [msg] (mut a App) {
				session_failed(mut a, msg)
			})
			return
		}
		key := unlock_private_key(enc.enc_private_key, wrap) or {
			post(gen, fn (mut a App) {
				logout(mut a, 'Your encryption key changed. Please sign in again.')
			})
			return
		}
		post(gen, fn [key] (mut a App) {
			a.private_key = key
			enter_home(mut a)
		})
	}()
}

fn session_failed(mut a App, msg string) {
	if msg == 'not authorized' {
		logout(mut a, 'Your session expired. Please sign in again.')
		return
	}
	a.busy = false
	a.status = msg
}

fn do_login(mut a App) {
	if a.busy {
		return
	}
	username := ui2.text('login_user').trim_space()
	password := ui2.text('login_pass')
	if username == '' || password == '' {
		a.status = 'Enter your username and password'
		return
	}
	ui2.dismiss_keyboard()
	a.busy = true
	a.status = 'Signing in…'
	gen := a.session_gen
	spawn fn [gen, username, password] () {
		token := login_request(username, password) or {
			fail_login(gen, err.msg())
			return
		}
		api := Api{
			token: token
		}
		me := api.me() or {
			fail_login(gen, err.msg())
			return
		}
		enc := api.encryption_me() or {
			fail_login(gen, err.msg())
			return
		}
		if enc.enc_private_key == '' || enc.enc_key_salt == '' {
			fail_login(gen, 'Encryption is not set up for this account yet. Sign in once at volt.im to create your keys, then try again.')
			return
		}
		if enc.enc_uses_separate_key {
			post(gen, fn [api, me, enc] (mut a App) {
				a.api = api
				a.username = me.name
				a.user_id = me.id.int()
				a.pending_enc = enc
				a.busy = false
				a.status = ''
				a.screen = .unlock
			})
			return
		}
		post(gen, fn (mut a App) {
			a.status = 'Unlocking your messages…'
		})
		unlock_with(gen, api, me.name, me.id.int(), enc, password, true)
	}()
}

fn fail_login(gen int, msg string) {
	post(gen, fn [msg] (mut a App) {
		a.busy = false
		a.status = msg
	})
}

fn do_unlock(mut a App) {
	if a.busy {
		return
	}
	material := ui2.text('unlock_key')
	if material == '' {
		a.status = 'Enter your encryption key'
		return
	}
	ui2.dismiss_keyboard()
	a.busy = true
	a.status = 'Unlocking your messages…'
	gen := a.session_gen
	api := a.api
	name := a.username
	id := a.user_id
	enc := a.pending_enc
	spawn fn [gen, api, name, id, enc, material] () {
		unlock_with(gen, api, name, id, enc, material, false)
	}()
}

// unlock_with derives the wrap key (the slow part) and opens the session.
fn unlock_with(gen int, api Api, name string, id int, enc EncryptionMe, material string, is_password bool) {
	wrap := derive_wrap_key(material, enc.enc_key_salt) or {
		fail_login(gen, err.msg())
		return
	}
	key := unlock_private_key(enc.enc_private_key, wrap) or {
		fail_login(gen, if is_password {
			'Could not unlock your messages with this password.'
		} else {
			'Wrong encryption key.'
		})
		return
	}
	post(gen, fn [api, name, id, wrap, key] (mut a App) {
		a.api = api
		a.username = name
		a.user_id = id
		a.wrap_key = wrap
		a.private_key = key
		save_session(Session{
			token:    api.token
			username: name
			user_id:  id
			wrap_key: hex.encode(wrap)
			host:     base_url
		})
		ui2.set_text('login_pass', '')
		ui2.set_text('unlock_key', '')
		enter_home(mut a)
	})
}

fn enter_home(mut a App) {
	a.busy = false
	a.status = ''
	a.notifier.set_user(a.user_id, a.username)
	platform_stay_connected(true)
	if a.screen != .chat {
		a.screen = .home
	}
	load_home(mut a)
	start_socket(mut a)
}

fn logout(mut a App, reason string) {
	a.session_gen++
	clear_session()
	a.notifier.set_user(0, '')
	platform_stay_connected(false)
	platform_clear_notifications()
	a.pending_open = OpenChatRequest{}
	a.home_loaded = false
	a.keys.clear()
	a.api = Api{}
	a.private_key = RsaKey{}
	a.wrap_key = []
	a.username = ''
	a.user_id = 0
	a.dms = []
	a.servers = []
	a.server = ServerItem{}
	a.channels = []
	a.chat = ChatItem{}
	a.msgs = []
	a.sending = 0
	a.images = map[string]ImageState{}
	a.image_queue = []
	a.image_workers = 0
	a.busy = false
	a.status = reason
	a.tab = .direct
	a.screen = .login
}

// ── Lists ─────────────────────────────────────────────────────────

fn load_home(mut a App) {
	gen := a.session_gen
	api := a.api
	spawn fn [gen, api] () {
		dms := api.dm_chats() or {
			msg := err.msg()
			post(gen, fn [msg] (mut a App) {
				session_failed(mut a, msg)
			})
			return
		}
		servers := api.servers() or { []ApiServer{} }
		post(gen, fn [dms, servers] (mut a App) {
			mut items := dms.map(chat_item(it, true))
			items.sort(a.last_msg_time > b.last_msg_time)
			a.dms = items
			a.servers = servers.filter(it.id > 0).map(ServerItem{
				id:           it.id
				name:         it.name
				long_name:    it.long_name
				nr_unread:    it.nr_unread
				is_community: it.is_community
			})
			if a.status == 'Connecting…' {
				a.status = ''
			}
			a.notifier.set_servers(a.servers)
			a.home_loaded = true
			try_pending_open(mut a)
		})
	}()
}

fn open_server(mut a App, server ServerItem) {
	a.server = server
	a.channels = []
	gen := a.session_gen
	api := a.api
	spawn fn [gen, api, server] () {
		chats := api.server_chats(server.id) or {
			msg := err.msg()
			post(gen, fn [msg] (mut a App) {
				a.status = msg
			})
			return
		}
		post(gen, fn [chats, server] (mut a App) {
			if a.server.id == server.id {
				a.channels = chats.map(chat_item(it, !server.is_community))
				try_pending_open(mut a)
			}
		})
	}()
}

// ── Messages ──────────────────────────────────────────────────────

fn open_chat(mut a App, chat ChatItem) {
	a.chat = chat
	a.msgs = []
	a.has_more = false
	a.loading_older = true
	a.status = ''
	a.screen = .chat
	ui2.set_text('composer', '')
	mark_read(mut a, chat.id)
	platform_seen_chat(chat.id)
	gen := a.session_gen
	c := a.crypto()
	spawn fn [gen, c, chat] () {
		mut cr := c
		items := cr.fetch(chat.id, 0) or {
			msg := err.msg()
			post(gen, fn [msg] (mut a App) {
				a.loading_older = false
				a.status = msg
			})
			return
		}
		post(gen, fn [items, chat] (mut a App) {
			if a.chat.id != chat.id {
				return
			}
			a.loading_older = false
			a.msgs = merge_messages(a.msgs, items)
			a.has_more = items.len >= 100
			a.transcript_gen++
			a.scroll_bottom = 2
		})
	}()
}

fn load_older(mut a App) {
	if a.loading_older || !a.has_more || a.msgs.len == 0 {
		return
	}
	a.loading_older = true
	gen := a.session_gen
	c := a.crypto()
	chat_id := a.chat.id
	before := a.msgs[0].id
	spawn fn [gen, c, chat_id, before] () {
		mut cr := c
		items := cr.fetch(chat_id, before) or {
			post(gen, fn (mut a App) {
				a.loading_older = false
			})
			return
		}
		post(gen, fn [items, chat_id] (mut a App) {
			if a.chat.id != chat_id {
				return
			}
			before_h := transcript_height(a.msgs, transcript_width())
			a.msgs = merge_messages(a.msgs, items)
			a.keep_offset = transcript_height(a.msgs, transcript_width()) - before_h
			a.has_more = items.len >= 100
			a.loading_older = false
		})
	}()
}

fn merge_messages(existing []MsgItem, incoming []MsgItem) []MsgItem {
	mut seen := map[int]bool{}
	mut out := []MsgItem{cap: existing.len + incoming.len}
	for m in existing {
		seen[m.id] = true
		out << m
	}
	for m in incoming {
		if !seen[m.id] {
			seen[m.id] = true
			out << m
		}
	}
	out.sort(a.id < b.id)
	return out
}

fn mark_read(mut a App, chat_id int) {
	for i, c in a.dms {
		if c.id == chat_id {
			a.dms[i] = ChatItem{
				...c
				nr_unread: 0
			}
		}
	}
	for i, c in a.channels {
		if c.id == chat_id {
			a.channels[i] = ChatItem{
				...c
				nr_unread: 0
			}
		}
	}
}

fn send_current(mut a App) {
	text := ui2.text('composer').trim_space()
	if text == '' || a.chat.id == 0 {
		return
	}
	ui2.set_text('composer', '')
	a.sending++
	a.status = ''
	gen := a.session_gen
	c := a.crypto()
	chat := a.chat
	client_id := rand.uuid_v4()
	spawn fn [gen, c, chat, text, client_id] () {
		mut cr := c
		msg := cr.send(chat, text, client_id) or {
			reason := err.msg()
			post(gen, fn [reason, text] (mut a App) {
				a.sending--
				a.status = 'Not sent: ${reason}'
				if ui2.text('composer') == '' {
					ui2.set_text('composer', text)
				}
			})
			return
		}
		post(gen, fn [msg] (mut a App) {
			a.sending--
			add_live_message(mut a, msg)
		})
	}()
}

// open_chat_request opens a tapped notification's chat, now or once the
// session and its lists are ready.
fn open_chat_request(mut a App, req OpenChatRequest) {
	if a.screen in [.login, .unlock] {
		return
	}
	a.pending_open = req
	try_pending_open(mut a)
}

fn try_pending_open(mut a App) {
	req := a.pending_open
	if req.chat_id == 0 || !a.home_loaded {
		return
	}
	for chat in a.dms {
		if chat.id == req.chat_id {
			a.pending_open = OpenChatRequest{}
			a.tab = .direct
			open_chat(mut a, chat)
			return
		}
	}
	if req.server_id > 0 {
		if a.server.id == req.server_id {
			for chat in a.channels {
				if chat.id == req.chat_id {
					a.pending_open = OpenChatRequest{}
					a.tab = .servers
					open_chat(mut a, chat)
					return
				}
			}
			if a.channels.len == 0 {
				return // Still loading.
			}
		} else {
			for server in a.servers {
				if server.id == req.server_id {
					a.tab = .servers
					if a.screen == .chat {
						a.screen = .home
					}
					open_server(mut a, server)
					return
				}
			}
		}
	}
	// Gone, or no longer ours.
	a.pending_open = OpenChatRequest{}
}

// ── Live updates ──────────────────────────────────────────────────

fn start_socket(mut a App) {
	gen := a.session_gen
	c := a.crypto()
	token := a.api.token
	notifier := a.notifier
	owner := platform_claim_socket()
	spawn fn [gen, c, token, notifier, owner] () {
		run_socket(token, fn [gen, owner] () bool {
			return app().session_gen == gen && platform_socket_owner() == owner
		}, fn [gen, c, notifier] (frame string) {
			raw := parse_live_message(frame) or { return }
			mut cr := c
			msg := cr.decrypt_item(raw, mut map[string]bool{})
			mut n := notifier
			if note := n.notification(raw, msg, platform_foreground()) {
				platform_notify(note)
			}
			post(gen, fn [msg] (mut a App) {
				add_live_message(mut a, msg)
			})
		})
	}()
}

fn add_live_message(mut a App, msg MsgItem) {
	if a.screen == .chat && a.chat.id == msg.chat_id {
		a.msgs = merge_messages(a.msgs, [msg])
		a.scroll_bottom = 2
		return
	}
	now := int(time.now().unix())
	mut known := false
	for i, c in a.dms {
		if c.id == msg.chat_id {
			known = true
			a.dms[i] = ChatItem{
				...c
				nr_unread:     c.nr_unread + if msg.user_id == a.user_id { 0 } else { 1 }
				last_msg_time: now
			}
		}
	}
	for i, c in a.channels {
		if c.id == msg.chat_id {
			known = true
			a.channels[i] = ChatItem{
				...c
				nr_unread:     c.nr_unread + if msg.user_id == a.user_id { 0 } else { 1 }
				last_msg_time: now
			}
		}
	}
	if known {
		a.dms.sort(a.last_msg_time > b.last_msg_time)
	} else if a.screen == .home {
		// A conversation we have not listed yet, such as a new DM.
		load_home(mut a)
	}
}

// ── Crypto on workers ─────────────────────────────────────────────

fn (mut c Crypto) fetch(chat_id int, before int) ![]MsgItem {
	raw := c.api.messages(chat_id, before)!
	mut tried := map[string]bool{}
	mut out := []MsgItem{cap: raw.len}
	for m in raw {
		out << c.decrypt_item(m, mut tried)
	}
	return out
}

fn (mut c Crypto) decrypt_item(m ApiMsg, mut tried map[string]bool) MsgItem {
	mut text := m.text
	if is_encrypted_text(m.text) {
		text = if key := c.chat_key(m.chat_id, message_epoch(m.text), mut tried) {
			decrypt_message(m.text, key) or { '[could not decrypt message]' }
		} else {
			'[encrypted message]'
		}
	} else {
		text = text.replace('&lt;', '<').replace('&gt;', '>').replace('&amp;', '&')
	}
	return msg_item(m, text)
}

// msg_item makes a transcript entry from a message and its plaintext,
// recognizing file messages.
fn msg_item(m ApiMsg, text string) MsgItem {
	file := parse_file_message(text) or { FileInfo{} }
	return MsgItem{
		id:      m.id
		user:    m.user
		user_id: m.user_id
		time:    m.time
		chat_id: m.chat_id
		text:    if file.id > 0 { file_row_text(file) } else { text }
		file:    file
	}
}

// chat_key finds the key a chat's messages of one epoch were written with.
// `tried` remembers keys this batch already failed to find.
fn (mut c Crypto) chat_key(chat_id int, epoch int, mut tried map[string]bool) ![]u8 {
	id := '${chat_id}:${epoch}'
	if key := c.keys.get(id) {
		return key
	}
	if tried[id] {
		return error('no key')
	}
	tried[id] = true
	info := c.api.chat_encryption(chat_id)!
	recipients := if epoch == info.enc_epoch {
		info.enc_keys
	} else {
		history := json2.decode[map[string]string](if info.enc_key_history == '' {
			'{}'
		} else {
			info.enc_key_history
		}) or { map[string]string{} }
		history['${epoch}'] or { '' }
	}
	key_map := json2.decode[map[string]string](recipients) or { map[string]string{} }
	wrapped := key_map['${c.user_id}'] or { return error('no key') }
	raw := rsa_unwrap(c.key, wrapped)!
	c.keys.set(id, raw)
	return raw
}

// current_key returns the chat's key for new messages, creating it for every
// member when the chat has none yet and sharing it with members who lack it.
fn (mut c Crypto) current_key(chat_id int) !([]u8, int) {
	me := '${c.user_id}'
	for attempt in 0 .. 3 {
		info := c.api.chat_encryption(chat_id)!
		mut key_map := json2.decode[map[string]string](if info.enc_keys == '' {
			'{}'
		} else {
			info.enc_keys
		}) or { map[string]string{} }
		mut raw := []u8{}
		if wrapped := key_map[me] {
			raw = rsa_unwrap(c.key, wrapped)!
		} else if key_map.len > 0 {
			return error('this conversation has not shared its key with you yet')
		} else {
			raw = random_bytes(32)
		}
		mut changed := false
		for user in info.users {
			uid := '${user.id}'
			if user.enc_public_key == '' || uid in key_map {
				continue
			}
			key_map[uid] = rsa_wrap(user.enc_public_key, raw)!
			changed = true
		}
		if me !in key_map {
			return error('your account has no encryption key')
		}
		if changed {
			c.api.save_chat_keys(chat_id, key_map, info) or {
				if attempt < 2 {
					continue
				}
				return err
			}
		}
		c.keys.set('${chat_id}:${info.enc_epoch}', raw)
		return raw, info.enc_epoch
	}
	return error('chat keys changed, try again')
}

fn (mut c Crypto) send(chat ChatItem, text string, client_id string) !MsgItem {
	return c.send_with_bridge_text(chat, text, text, client_id)
}

// send_with_bridge_text sends an encrypted message; bridged chats also get
// bridge_text. A 409 means the chat's key changed in between: encrypt again.
fn (mut c Crypto) send_with_bridge_text(chat ChatItem, text string, bridge_text string, client_id string) !MsgItem {
	for attempt := 0; true; attempt++ {
		key, epoch := c.current_key(chat.id)!
		body := encrypt_message(text, key, epoch)!
		resp := post_chat_message(c.api, chat, body, bridge_text, client_id)
		msg := resp or {
			if err.code() == 409 && attempt < 2 {
				continue
			}
			return err
		}
		return msg_item(msg, text)
	}
	return error('unreachable')
}

fn post_chat_message(api Api, chat ChatItem, body string, bridge_text string, client_id string) !ApiMsg {
	if chat.bridged {
		return api.send_bridged_message(chat.id, BridgedMessageRequest{
			text:        body
			client_id:   client_id
			bridge_text: bridge_text
		})
	}
	return api.send_message(chat.id, NewMessageRequest{
		text:      body
		client_id: client_id
	})
}
