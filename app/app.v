// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import encoding.hex
import os
import rand
import sync
import time
import ui
import x.json2

enum Screen {
	login
	unlock
	home
	chat
	settings
	music
}

enum HomeTab {
	direct
	servers
}

struct ChatItem {
	bot_id            int
	id                int
	thread_id         int
	server_id         int
	read_only         bool
	name              string
	nr_unread         int
	last_msg_time     int
	last_msg_id       int
	last_message_time i64
	is_partner_online bool
	bridged           bool
	is_dm             bool
	is_saved          bool
	can_call          bool
	can_pin           bool
	// DMs and group chats, where pasted images disappear from the server once
	// every member has a copy. Community channels have no fixed audience.
	private         bool
	contact_user_id int
	contact_display_name string
	avatar_user_id  int
mut:
	contact_nickname string
}

fn (chat ChatItem) display_name() string {
	if chat.contact_nickname != '' {
		return chat.contact_nickname
	}
	if chat.contact_display_name != '' {
		return chat.contact_display_name
	}
	if chat.is_saved && chat.name == 'Saved Messages' {
		return tr('Saved Messages')
	}
	return chat.name
}

fn chat_item(c ApiChat, private bool) ChatItem {
	is_saved := c.user1_id > 0 && c.user1_id == c.user2_id
	avatar_user_id := if is_saved { c.user1_id } else { c.contact_user_id }
	return ChatItem{
		bot_id:            c.bot_id
		id:                c.id
		server_id:         c.server_id
		read_only:         c.read_only
		name:              c.name
		nr_unread:         c.nr_unread
		last_msg_time:     c.last_msg_time
		last_msg_id:       c.last_msg_id
		last_message_time: c.last_message_time
		is_partner_online: c.is_partner_online
		bridged:           c.discord_bridge_id != '' || c.tg_bridge_id != ''
		is_dm:             c.user1_id != 0 || c.user2_id != 0
		is_saved:          is_saved
		can_pin:           private && !c.read_only
		can_call:          c.user1_id > 0 && c.user2_id > 0 && c.user1_id != c.user2_id
		private:           private && !c.read_only
		contact_user_id:   c.contact_user_id
		avatar_user_id:    avatar_user_id
		contact_nickname:  c.contact_nickname
		contact_display_name: c.contact_display_name
	}
}

struct ServerItem {
	creator_id   int
	id           int
	name         string
	long_name    string
	nr_unread    int
	is_community bool
}

// SendState is how far one of the user's own messages got: shown at once
// with a clock, one check once the server has it, two once another member
// read it (`id <= App.read_up_to`). Everyone else's messages are .received.
enum SendState {
	received
	pending
	failed
	sent
}

struct MsgItem {
	bot_keyboard [][]BotKeyboardButton
	id             int
	user           string
	user_id        int
	time           i64
	chat_id        int
	text           string   // decrypted, ready to show
	call_duration_ms i64
	file           FileInfo // set (id > 0) for a file message
	client_id      string   // set while this device sends it; id is 0 until then
	state          SendState
	reply_to_id    int
	thread_id      int
	thread_reply_count int
	revision       int
	edited_at      i64
	pinned_at      i64
	is_deleted     bool
	decrypt_failed bool
	reactions      []ApiReaction

	author_display_name  string
	author_is_premium    bool
	author_premium_emoji string
}

// Outgoing is a message typed here that the server has not confirmed.
struct Outgoing {
	chat ChatItem
	item MsgItem
}

// KeyCache holds unwrapped chat keys by "chat:epoch". Workers share it.
@[heap]
struct KeyCache {
mut:
	mu          &sync.Mutex = sync.new_mutex()
	keys        map[string][]u8
	send_epochs map[int]int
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

fn (mut kc KeyCache) send_epoch(chat_id int) ?int {
	kc.mu.lock()
	defer {
		kc.mu.unlock()
	}
	return kc.send_epochs[chat_id] or { return none }
}

fn (mut kc KeyCache) remember_send_epoch(chat_id int, epoch int) {
	kc.mu.lock()
	if epoch >= kc.send_epochs[chat_id] {
		kc.send_epochs[chat_id] = epoch
	}
	kc.mu.unlock()
}

fn (mut kc KeyCache) forget_send_epoch(chat_id int, epoch int) {
	kc.mu.lock()
	if kc.send_epochs[chat_id] == epoch {
		kc.send_epochs.delete(chat_id)
	}
	kc.mu.unlock()
}

// Crypto is what a worker needs to read and write a session's messages.
struct Crypto {
	api     Api
	key     RsaKey
	user_id int
	is_admin bool
mut:
	keys &KeyCache
}

@[heap]
struct App {
mut:
	bot_callback BotCallbackState
	started              bool
	screen               Screen = .login
	tab                  HomeTab
	busy                 bool
	refresh_home         bool // a pull-to-refresh reload of the home lists is running
	refresh_channels     int  // server id whose channel list is reloading after a pull
	status               string
	language             InterfaceLanguage
	active_language      InterfaceLanguage = .english
	language_save_failed bool
	dark_theme           bool = true
	theme_save_failed    bool
	// Bumped on logout so results of the old session's workers are dropped.
	session_gen int
	// Session
	api         Api
	username    string
	display_name DisplayNameSettings
	user_id     int
	is_admin    bool
	private_key RsaKey
	wrap_key    []u8
	pending_enc EncryptionMe // Waiting for the separate encryption key.
	keys        &KeyCache = &KeyCache{}
	// Account preference shared with the mobile web view.
	mobile_messages_left bool
	alignment_busy       bool
	alignment_error      string
	appearance           AppearanceSettings
	history_search       HistorySearch
	pin_pending          map[int]bool
	chat_pins            ChatPins
	wallpaper            WallpaperSettings
	// Data
	dms               []ChatItem
	servers           []ServerItem
	server            ServerItem // Open in the servers tab; id 0 lists servers.
	channels          []ChatItem
	chat              ChatItem
	rename_contact    ContactRename
	message_edit      MessageEdit
	message_delete    MessageDelete
	msgs              []MsgItem
	thread_root       MsgItem
	thread_browser    ThreadBrowser
	thread_browser_generation int
	parent_chat_draft string
	reply_to_id       int
	reply_sources     map[int]MsgItem
	reply_scope       int
	message_actions_target int
	reaction_target   int
	pending_reactions map[string]bool
	has_more          bool
	loading_older     bool
	sending           int
	// Typed messages not yet confirmed, sent one at a time in order.
	outbox          []Outgoing
	outbox_busy     bool
	read_up_to      int // The highest message id another member read in the open chat.
	my_read_id      int // The last read receipt this device sent for the open chat.
	latest_incoming int
	scroll_bottom   int // Builds that should pin the transcript to its end.
	keep_offset     f64 // Height added above the transcript by a history load.
	scroll_target   f64
	scroll_builds   int
	// A new transcript id when history first arrives: ui opens a new scroll
	// view at its end in the same frame, with no jump from the top.
	transcript_gen    int
	transcript_new    bool
	transcript_layout TranscriptLayout
	emotes            map[string]bool
	sticker_picker    bool
	panel_tab         PanelTab
	emoji_search      string
	emoji_category    int = -1
	emoji_recent      []string
	stickers          StickerPacks
	image_viewer      ImageViewer
	media             ChatMedia
	storage           StorageState
	// The Android draft's layout and Send tap are processed on the UI thread.
	composer_layout ComposerLayout
	typing_outgoing TypingUpdate
	typing_updates  chan TypingUpdate = chan TypingUpdate{cap: 8}
	typing_timer    ui.TimerId
	chat_list_timer ui.TimerId
	chat_typers     map[int]ChatTyper
	avatars         map[int]AvatarState
	avatar_queue    []AvatarJob
	avatar_workers  int
	avatar_request  int
	// Images by image_key: what each shows and whether its copy was acked.
	images          map[string]ImageState
	image_queue     []ImageJob
	image_workers   int
	// Link previews by URL, in cache order.
	link_previews        map[string]LinkPreview
	link_preview_order   []string
	link_preview_queue   []string
	link_preview_workers int
	link_previews_enabled bool // Off until the user turns it on; kept on the device.
	clip_image      bool // The clipboard holds an image, as last checked.
	clip_checked    i64  // When, in ms; checking is an IPC call on phones.
	photo_pick      PhotoPick
	pending_image   PendingImage
	revealed_images map[int]bool
	video_mode      bool
	choosing_camera bool
	circle_settings CircleSettings
	circle_save_failed bool
	voice_draft     VoiceDraft
	voice_transcript VoiceTranscript
	music           MusicState
	voice_playback  VoicePlayback
	voice_next_id   int
	voice_polling   bool
	call            VoiceCall
	call_generation int
	call_notice     string
	// Notifications
	viewing      int             // Last told to the Android service.
	pending_open OpenChatRequest // A tapped notification's chat, until it can open.
	home_loaded  bool

	// Android Sharesheet content and drafts kept while choosing a target.
	composer_seed      string
	incoming_share     IncomingShare
	shared_music_uris  []string
	chat_drafts        map[int]string
	chat_drafts_user   int

	// Platform
	back_enabled bool
	bottom_inset f64 // Keyboard or home indicator height last laid out.
	// Results from workers, applied on the UI thread.
	inbox_mu &sync.Mutex = sync.new_mutex()
	inbox    []AppUpdate
}

struct AppUpdate {
	generation int
	apply      fn (mut a App) = unsafe { nil }
}

const app_state = &App{}

fn app() &App {
	return unsafe { app_state }
}

// post transfers a one-shot callback to the UI thread. Results from old
// sessions are discarded. Use -1 for callbacks that also clean up stale results.
fn post(gen int, f fn (mut a App)) {
	mut a := app()
	a.inbox_mu.lock()
	a.inbox << AppUpdate{
		generation: gen
		apply:      f
	}
	a.inbox_mu.unlock()
	volt_request_refresh()
}

fn drain_inbox(mut a App) {
	a.inbox_mu.lock()
	items := a.inbox
	a.inbox = []AppUpdate{}
	a.inbox_mu.unlock()
	for update in items {
		if update.generation == -1 || update.generation == a.session_gen {
			update.apply(mut a)
		}
		$if android {
			android_release_callback(voidptr(update.apply))
		}
	}
}

fn (a &App) crypto() Crypto {
	return Crypto{
		api:     a.api
		key:     a.private_key
		user_id: a.user_id
		is_admin: a.is_admin
		keys:    a.keys
	}
}

// ── Session ───────────────────────────────────────────────────────

fn start(mut a App) {
	a.started = true
	if voice_media_available() {
		os.rmdir_all(voice_temp_dir()) or {}
	}
	platform_init()
	dir := platform_data_dir()
	apply_dark_theme(mut a, load_dark_theme(dir))
	a.language = load_interface_language(dir)
	a.circle_settings = load_circle_settings(dir)
	a.active_language = effective_interface_language(a.language)
	a.link_previews_enabled = load_link_previews_enabled(dir)
	os.rmdir_all(avatars_dir()) or {}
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
		is_admin := enc.is_admin
		post(gen, fn [key, is_admin] (mut a App) {
			a.private_key = key
			a.is_admin = is_admin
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
	username := volt_text('login_user').trim_space()
	password := volt_text('login_pass')
	if username == '' || password == '' {
		a.status = 'Enter your username and password'
		return
	}
	volt_dismiss_keyboard()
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
	material := volt_text('unlock_key')
	if material == '' {
		a.status = 'Enter your encryption key'
		return
	}
	volt_dismiss_keyboard()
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
	is_admin := enc.is_admin
	post(gen, fn [api, name, id, wrap, key, is_admin] (mut a App) {
		a.api = api
		a.username = name
		a.user_id = id
		a.is_admin = is_admin
		a.wrap_key = wrap
		a.private_key = key
		save_session(Session{
			token:    api.token
			username: name
			user_id:  id
			wrap_key: hex.encode(wrap)
			host:     base_url
		})
		volt_set_text('login_pass', '')
		volt_set_text('unlock_key', '')
		enter_home(mut a)
	})
}

fn enter_home(mut a App) {
	a.busy = false
	a.status = ''
	if a.screen != .chat {
		a.screen = .home
	}
	load_home(mut a)
	update_display_name(mut a, none)
	update_message_alignment(mut a, none)
	update_chat_appearance(mut a, none)
	load_wallpaper(mut a)
	load_sticker_packs(mut a)
	start_socket(mut a)
	spawn watch_image_recoveries(a.session_gen, a.crypto())
}

// A read or write runs at a time so a late read cannot undo a settings change.
fn update_message_alignment(mut a App, choice ?bool) {
	if a.alignment_busy || a.api.token == '' {
		return
	}
	a.alignment_busy = true
	a.alignment_error = ''
	gen := a.session_gen
	api := a.api
	spawn fn [gen, api, choice] () {
		result := if left := choice {
			api.set_message_alignment(left)
		} else {
			api.message_alignment()
		} or {
			message := if choice == none {
				'Could not load message alignment'
			} else {
				'Could not save message alignment'
			}
			post(gen, fn [message] (mut a App) {
				a.alignment_busy = false
				a.alignment_error = message
			})
			return
		}
		post(gen, fn [result] (mut a App) {
			a.alignment_busy = false
			a.mobile_messages_left = result.mobile_messages_left
		})
	}()
}

fn logout(mut a App, reason string) {
	stop_music(mut a)
	close_music_profile(mut a)
	a.music = MusicState{}
	stop_composer_typing(mut a)
	clear_chat_typing(mut a)
	a.typing_updates.close()
	a.typing_updates = chan TypingUpdate{cap: 8}
	close_voice_transcript(mut a)
	a.choosing_camera = false
	clear_voice_draft(mut a)
	stop_voice_playback(mut a)
	finish_voice_call(mut a, '', voice_exit_signal(a.call.phase))
	a.call_notice = ''
	a.session_gen++
	a.refresh_home = false
	a.refresh_channels = 0
	clear_avatar_cache(mut a)
	a.avatar_workers = 0
	clear_session()
	platform_stay_connected(false, a.session_gen)
	platform_clear_notifications()
	a.pending_open = OpenChatRequest{}
	a.home_loaded = false
	a.keys = &KeyCache{}
	a.api = Api{}
	a.private_key = RsaKey{}
	a.wrap_key = []
	a.username = ''
	a.display_name = DisplayNameSettings{}
	a.user_id = 0
	a.is_admin = false
	a.mobile_messages_left = false
	a.alignment_busy = false
	a.alignment_error = ''
	a.appearance = AppearanceSettings{}
	a.wallpaper.clear()
	a.photo_pick = PhotoPick{}
	a.composer_seed = ''
	forget_chat_drafts(mut a)
	a.dms = []
	a.servers = []
	a.server = ServerItem{}
	a.channels = []
	a.chat = ChatItem{}
	a.rename_contact = ContactRename{}
	close_message_edit(mut a)
	a.message_delete = MessageDelete{}
	reset_history_search(mut a)
	a.pin_pending.clear()
	a.storage = StorageState{}
	reset_chat_pins(mut a)
	reset_chat_media(mut a)
	a.image_viewer = ImageViewer{}
	discard_pending_image(mut a)
	a.revealed_images.clear()
	a.bot_callback = BotCallbackState{ serial: a.bot_callback.serial + 1 }
	a.msgs = []
	a.reply_to_id = 0
	a.reply_sources.clear()
	a.reaction_target = 0
	a.message_actions_target = 0
	a.sticker_picker = false
	reset_sticker_packs(mut a)
	a.pending_reactions.clear()
	a.transcript_layout = TranscriptLayout{}
	a.sending = 0
	a.outbox = []
	a.outbox_busy = false
	a.read_up_to = 0
	a.my_read_id = 0
	a.latest_incoming = 0
	a.images = map[string]ImageState{}
	a.image_queue = []
	a.image_workers = 0
	a.link_previews = map[string]LinkPreview{}
	a.link_preview_order = []
	a.link_preview_queue = []
	a.link_preview_workers = 0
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
				a.refresh_home = false
				session_failed(mut a, msg)
			})
			return
		}
		servers := api.servers() or { []ApiServer{} }
		post(gen, fn [dms, servers] (mut a App) {
			a.refresh_home = false
			mut items := dms.map(chat_item(it, true))
			items.sort(a.last_msg_time > b.last_msg_time)
			a.dms = items
			a.servers = servers.filter(it.id > 0).map(ServerItem{
				id:           it.id
				creator_id:   it.creator_id
				name:         it.name
				long_name:    it.long_name
				nr_unread:    it.nr_unread
				is_community: it.is_community
			})
			if a.status == 'Connecting…' {
				a.status = ''
			}
			a.home_loaded = true
			try_pending_open(mut a)
		})
	}()
}

enum RefreshTarget {
	ignore
	home
	channels
}

// refresh_target decides what a pull on the list with this id reloads.
// Pulls are ignored off the home screen, while signing in, while the same
// reload is still running, and for lists that are no longer shown.
fn refresh_target(a &App, id string) RefreshTarget {
	if a.screen != .home || a.busy {
		return .ignore
	}
	if id.starts_with('list_channels_') {
		if a.server.id > 0 && id == 'list_channels_${a.server.id}'
			&& a.refresh_channels != a.server.id {
			return .channels
		}
		return .ignore
	}
	if (id == 'list_direct' || id == 'list_servers') && !a.refresh_home {
		return .home
	}
	return .ignore
}

// list_refreshing reports whether the list with this id is reloading after a pull.
fn list_refreshing(a &App, id string) bool {
	if id == 'list_direct' || id == 'list_servers' {
		return a.refresh_home
	}
	return a.refresh_channels > 0 && id == 'list_channels_${a.refresh_channels}'
}

// refresh_list reloads the data behind a list the user pulled down. The
// native spinner keeps running while list_refreshing is true.
fn refresh_list(mut a App, id string) {
	match refresh_target(a, id) {
		.home {
			a.refresh_home = true
			load_home(mut a)
		}
		.channels {
			a.refresh_channels = a.server.id
			reload_server_channels(mut a, a.server)
		}
		.ignore {
			if !list_refreshing(a, id) {
				volt_end_pull_refresh(id)
			}
		}
	}
}

fn open_server(mut a App, server ServerItem) {
	a.server = server
	a.channels = []
	reload_server_channels(mut a, server)
}

// reload_server_channels fetches the server's channels and replaces the
// list only on success, so a failed reload keeps the current channels.
fn reload_server_channels(mut a App, server ServerItem) {
	gen := a.session_gen
	api := a.api
	spawn fn [gen, api, server] () {
		chats := api.server_chats(server.id) or {
			msg := err.msg()
			post(gen, fn [msg, server] (mut a App) {
				if a.refresh_channels == server.id {
					a.refresh_channels = 0
				}
				a.status = msg
			})
			return
		}
		post(gen, fn [chats, server] (mut a App) {
			if a.refresh_channels == server.id {
				a.refresh_channels = 0
			}
			if a.server.id == server.id {
				can_pin := !server.is_community || a.is_admin || a.user_id == server.creator_id
				a.channels = chats.map(ChatItem{ ...chat_item(it, !server.is_community), can_pin: can_pin })
				try_pending_open(mut a)
			}
		})
	}()
}

// ── Messages ──────────────────────────────────────────────────────

fn open_chat(mut a App, chat ChatItem) {
	a.parent_chat_draft = ''
	open_chat_scope(mut a, chat)
}

fn open_chat_scope(mut a App, chat ChatItem) {
	close_music_profile(mut a)
	close_message_edit(mut a)
	a.message_delete = MessageDelete{}
	stop_composer_typing(mut a)
	clear_chat_typing(mut a)
	close_thread_browser(mut a)
	a.thread_root = MsgItem{}
	close_voice_transcript(mut a)
	close_contact_rename(mut a)
	reset_history_search(mut a)
	a.pin_pending.clear()
	a.storage = StorageState{}
	reset_chat_pins(mut a)
	reset_chat_media(mut a)
	a.choosing_camera = false
	clear_voice_draft(mut a)
	stop_voice_playback(mut a)
	a.image_viewer = ImageViewer{}
	discard_pending_image(mut a)
	a.revealed_images.clear()
	a.chat = chat
	a.reply_to_id = 0
	a.reply_sources.clear()
	a.reaction_target = 0
	a.message_actions_target = 0
	a.sticker_picker = false
	a.reply_scope++
	// Messages still being sent stay at the end of the transcript.
	a.bot_callback = BotCallbackState{ serial: a.bot_callback.serial + 1 }
	a.msgs = a.outbox.filter(it.chat.id == chat.id && it.chat.thread_id == chat.thread_id).map(it.item)
	a.transcript_layout.invalidate_from(0)
	a.transcript_gen++
	a.transcript_new = true
	a.keep_offset = 0
	a.scroll_builds = 0
	a.scroll_bottom = 0
	a.read_up_to = 0
	a.my_read_id = 0
	a.latest_incoming = 0
	a.has_more = false
	a.loading_older = true
	a.status = ''
	a.screen = .chat
	volt_set_text('composer', '')
	draft := if chat.thread_id == 0 { chat_draft(mut a, chat.id) } else { '' }
	$if android {
		a.composer_seed = draft
	} $else {
		if draft != '' {
			volt_set_text('composer', draft)
		}
	}
	if chat.thread_id == 0 {
		mark_read(mut a, chat.id)
		platform_seen_chat(chat.id)
	}
	gen := a.session_gen
	transcript_gen := a.transcript_gen
	c := a.crypto()
	spawn fn [gen, c, chat, transcript_gen] () {
		mut cr := c
		page := cr.fetch_transcript(chat, 0) or {
			msg := err.msg()
			post(gen, fn [msg, transcript_gen] (mut a App) {
				if a.transcript_gen == transcript_gen {
					a.loading_older = false
					a.status = msg
				}
			})
			return
		}
		post(gen, fn [page, transcript_gen] (mut a App) {
			if a.transcript_gen != transcript_gen {
				return
			}
			a.loading_older = false
			update_thread_root(mut a, page.root)
			merge_history(mut a, page.messages)
			a.has_more = page.has_more
			a.transcript_gen++
			a.transcript_new = true
			a.scroll_bottom = 2
			refresh_read_receipts(mut a)
			load_pinned_messages(mut a)
		})
	}()
}

fn load_older(mut a App) {
	if a.loading_older || a.media.jump_id > 0 || !a.has_more || a.msgs.len == 0 {
		return
	}
	a.loading_older = true
	gen := a.session_gen
	transcript_gen := a.transcript_gen
	c := a.crypto()
	chat := a.chat
	before := a.msgs[0].id
	spawn fn [gen, c, chat, before, transcript_gen] () {
		mut cr := c
		page := cr.fetch_transcript(chat, before) or {
			post(gen, fn [transcript_gen] (mut a App) {
				if a.transcript_gen == transcript_gen {
					a.loading_older = false
				}
			})
			return
		}
		post(gen, fn [page, transcript_gen] (mut a App) {
			if a.transcript_gen != transcript_gen {
				return
			}
			width := a.transcript_width(chat_viewport_width())
			before_h := a.transcript_layout.update(a.msgs, width, a.mobile_messages_left, a.chat, a.emotes)
			update_thread_root(mut a, page.root)
			merge_history(mut a, page.messages)
			a.has_more = page.has_more
			a.keep_offset = a.transcript_layout.update(a.msgs, width, a.mobile_messages_left, a.chat, a.emotes) - before_h
			if !a.has_more {
				a.keep_offset -= older_h
			}
			a.loading_older = false
		})
	}()
}

fn merge_history(mut a App, items []MsgItem) {
	mut visible := []MsgItem{cap: items.len}
	for m in items {
		source := a.reply_sources[m.id]
		if a.is_admin || (!m.is_deleted && !source.is_deleted) {
			visible << if source.revision > m.revision { source } else { m }
		}
	}
	a.msgs = merge_messages(a.msgs, visible)
	a.transcript_layout.invalidate_from(0)
	for msg in visible {
		if !msg.is_deleted && msg.user_id != a.user_id && msg.id > a.latest_incoming {
			a.latest_incoming = msg.id
		}
	}
	load_reply_sources(mut a, a.msgs)
}

// merge_messages orders confirmed messages by id, with the ones still being
// sent (id 0) after them in the order they were typed. A confirmed copy of a
// message being sent replaces it.
fn merge_messages(existing []MsgItem, incoming []MsgItem) []MsgItem {
	mut seen := map[int]bool{}
	mut confirmed := map[string]bool{}
	for m in incoming {
		if m.id > 0 && m.state == .sent && m.client_id != '' {
			confirmed[m.client_id] = true
		}
	}
	mut out := []MsgItem{cap: existing.len + incoming.len}
	mut unsent := []MsgItem{}
	for m in existing {
		if m.id == 0 {
			if !confirmed[m.client_id] {
				unsent << m
			}
			continue
		}
		seen[m.id] = true
		out << m
	}
	for m in incoming {
		if m.id == 0 {
			unsent << m
		} else if !seen[m.id] {
			seen[m.id] = true
			out << m
		}
	}
	out.sort(a.id < b.id)
	out << unsent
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

// send_current shows the typed message at once and queues it for sending.
fn send_current(mut a App) {
	text := volt_text('composer').trim_space()
	if text == '' || a.chat.id == 0 || !thread_can_send(a) {
		return
	}
	stop_composer_typing(mut a)
	volt_set_text('composer', '')
	remember_composer_draft(mut a, '')
	send_text(mut a, expand_sticker_shortcodes(text, a.stickers.installed, a.emotes))
}

fn send_text(mut a App, text string) {
	if a.chat.id == 0 || !thread_can_send(a) {
		return
	}
	a.status = ''
	item := MsgItem{
		user:        a.username
		author_display_name: a.display_name.value
		user_id:     a.user_id
		time:        time.now().unix()
		chat_id:     a.chat.id
		thread_id:   a.chat.thread_id
		text:        text
		client_id:   rand.uuid_v4()
		state:       .pending
		reply_to_id: a.reply_to_id
	}
	a.reply_to_id = 0
	a.outbox << Outgoing{
		chat: a.chat
		item: item
	}
	a.msgs << item
	a.scroll_bottom = 2
	pump_outbox(mut a)
}

// pump_outbox sends the oldest waiting message, unless one is on its way.
// Its client_id makes a repeated send return the first copy.
fn pump_outbox(mut a App) {
	if a.outbox_busy {
		return
	}
	mut job := Outgoing{}
	for o in a.outbox {
		if o.item.state == .pending {
			job = o
			break
		}
	}
	if job.item.client_id == '' {
		return
	}
	a.outbox_busy = true
	gen := a.session_gen
	c := a.crypto()
	spawn fn [gen, c, job] () {
		mut cr := c
		msg := cr.send(job.chat, job.item.text, job.item.client_id, job.item.reply_to_id) or {
			reason := err.msg()
			client_id := job.item.client_id
			post(gen, fn [reason, client_id] (mut a App) {
				a.outbox_busy = false
				set_send_state(mut a, client_id, .failed)
				a.status = tr('Not sent: {reason}. Tap the message to retry.').replace('{reason}',
					error_text(reason))
				pump_outbox(mut a)
			})
			return
		}
		post(gen, fn [msg] (mut a App) {
			a.outbox_busy = false
			add_live_message(mut a, msg)
			pump_outbox(mut a)
		})
	}()
}

fn set_send_state(mut a App, client_id string, state SendState) {
	for i, o in a.outbox {
		if o.item.client_id == client_id {
			a.outbox[i] = Outgoing{
				...o
				item: MsgItem{
					...o.item
					state: state
				}
			}
		}
	}
	for i := a.msgs.len - 1; i >= 0 && a.msgs[i].id == 0; i-- {
		m := a.msgs[i]
		if m.client_id == client_id {
			a.msgs[i] = MsgItem{
				...m
				state: state
			}
			break
		}
	}
}

fn resend(mut a App, client_id string) {
	set_send_state(mut a, client_id, .pending)
	a.status = ''
	pump_outbox(mut a)
}

// send_read_receipt tells the other members of a DM or group chat how far
// this user has read it, once per newly shown message; build calls it.
// Community channels have no fixed audience, and a read event there would go
// to every member.
fn send_read_receipt(mut a App) {
	if a.screen != .chat || !a.chat.private {
		return
	}
	last := a.latest_incoming
	if last <= a.my_read_id || !platform_foreground() {
		return
	}
	a.my_read_id = last
	api := a.api
	gen := a.session_gen
	chat := a.chat
	scope := a.reply_scope
	spawn fn [api, gen, chat, scope, last] () {
		api.mark_read(chat, last) or {
			eprintln('read receipt: ${err}')
			if err.code() >= 400 && err.code() < 500 && err.code() != 429 {
				return
			}
			time.sleep(2 * time.second)
			post(gen, fn [scope, last] (mut a App) {
				if a.reply_scope == scope && a.my_read_id == last {
					a.my_read_id = 0
				}
			})
		}
	}()
}

fn refresh_read_receipts(mut a App) {
	if a.screen != .chat || !a.chat.private {
		return
	}
	gen := a.session_gen
	chat := a.chat
	scope := a.reply_scope
	c := a.crypto()
	spawn fn [gen, chat, scope, c] () {
		mut cr := c
		read_up_to := cr.read_up_to(chat)
		post(gen, fn [scope, read_up_to] (mut a App) {
			if a.reply_scope == scope && read_up_to > a.read_up_to {
				a.read_up_to = read_up_to
			}
		})
	}()
}

fn apply_read_event(mut a App, ev ApiReadEvent) {
	if ev.chat_id == a.chat.id && ev.thread_id == a.chat.thread_id && ev.user_id != a.user_id
		&& ev.message_id > a.read_up_to {
		a.read_up_to = ev.message_id
	}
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
						close_message_edit(mut a)
						a.message_delete = MessageDelete{}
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
	spawn send_typing_updates(a.api, a.typing_updates)
	gen := a.session_gen
	c := a.crypto()
	token := a.api.token
	alive := fn [gen] () bool {
		return app().session_gen == gen
	}
	on_open := fn [gen] () {
		post(gen, fn (mut a App) {
			clear_avatar_cache(mut a)
			refresh_read_receipts(mut a)
			load_pinned_messages(mut a)
		})
	}
	on_frame := fn [gen, c] (frame string) {
		if platform_voice_supported() {
			if signal := parse_voice_signal(frame) {
				post(gen, fn [signal] (mut a App) {
					receive_voice_signal(mut a, signal)
				})
				return
			}
		}
		if ev := parse_avatar_event(frame) {
			post(gen, fn [ev] (mut a App) {
				invalidate_avatar(mut a, ev.user_id)
			})
			return
		}
		if ev := parse_typing_event(frame) {
			post(gen, fn [ev] (mut a App) {
				apply_typing_event(mut a, ev)
			})
			return
		}
		if ev := parse_read_event(frame) {
			post(gen, fn [ev] (mut a App) {
				apply_read_event(mut a, ev)
			})
			return
		}
		if ev := parse_thread_clear(frame) {
			post(gen, fn [ev] (mut a App) {
				clear_chat_list_time(mut a.dms, ev.conversation)
				apply_thread_clear(mut a, ev.conversation)
			})
			return
		}
		if ev := parse_message_change(frame) {
			mut cr := c
			msg := cr.decrypt_item(ev.message, mut map[string]bool{})
			post(gen, fn [msg] (mut a App) {
				receive_message_change(mut a, msg)
			})
			return
		}
		raw := parse_live_message(frame) or { return }
		mut cr := c
		msg := cr.decrypt_item(raw, mut map[string]bool{})
		post(gen, fn [msg] (mut a App) {
			add_live_message(mut a, msg)
		})
	}
	$if android {
		platform_stay_connected(true, gen)
		spawn read_android_socket(gen, alive, on_open, on_frame)
	} $else {
		spawn run_socket(token, alive, on_open, on_frame)
	}
}

fn add_live_message(mut a App, msg MsgItem) {
	if msg.id <= 0 {
		return
	}
	own := msg.user_id == a.user_id
	if own && msg.client_id != '' {
		// The confirmation of a message this device sent: REST reply or echo.
		for i, pending in a.outbox {
			if pending.item.client_id == msg.client_id {
				a.outbox.delete(i)
				break
			}
		}
	}
	if a.screen == .chat && a.chat.id == msg.chat_id && a.chat.thread_id == msg.thread_id {
		a.chat_typers.delete(msg.user_id)
		if a.reply_sources[msg.id].is_deleted {
			return
		}
		keep_position := a.media.highlight_id > 0 && (a.media.scroll_id > 0
			|| a.scroll_builds > 0 || (a.transcript_layout.rows.len > 0
			&& volt_scroll_offset('transcript_${a.chat.id}_${a.transcript_gen}') + a.media.viewport_h <
				a.transcript_layout.rows.last().end + if a.has_more { older_h } else { 0.0 }))
		update_chat_list_message(mut a, msg, false)
		if !insert_live_message(mut a, msg, own) {
			return
		}
		load_reply_sources(mut a, [msg])
		if !own && msg.id > a.latest_incoming {
			a.latest_incoming = msg.id
		}
		if !keep_position {
			a.scroll_bottom = 2
		}
		return
	}
	if msg.thread_id == 0 && !update_chat_list_message(mut a, msg, !own)
		&& chat_list_visible(a) {
		// A conversation we have not listed yet, such as a new DM.
		load_home(mut a)
	}
}

fn update_chat_list_message(mut a App, msg MsgItem, unread bool) bool {
	if msg.thread_id > 0 || msg.is_deleted {
		return false
	}
	if update_list_row_message(mut a.dms, msg, unread) {
		a.dms.sort(a.last_msg_time > b.last_msg_time)
		return true
	}
	return update_list_row_message(mut a.channels, msg, unread)
}

fn update_list_row_message(mut chats []ChatItem, msg MsgItem, unread bool) bool {
	for i, chat in chats {
		if chat.id != msg.chat_id {
			continue
		}
		if msg.id > chat.last_msg_id {
			chats[i] = ChatItem{
				...chat
				nr_unread:         chat.nr_unread + if unread { 1 } else { 0 }
				last_msg_time:     int(msg.time)
				last_msg_id:       msg.id
				last_message_time: msg.time
			}
		} else if unread && msg.id < chat.last_msg_id {
			chats[i] = ChatItem{ ...chat, nr_unread: chat.nr_unread + 1 }
		}
		return true
	}
	return false
}

fn clear_chat_list_time(mut chats []ChatItem, boundary ApiThreadClearBoundary) {
	for i, chat in chats {
		if chat.id == boundary.chat_id && chat.last_msg_id <= boundary.cleared_id {
			chats[i] = ChatItem{ ...chat, last_msg_id: boundary.cleared_id, last_message_time: 0 }
			return
		}
	}
}

const chat_list_time_pending = i64(-1)

fn refresh_deleted_chat_list_time(mut a App, msg MsgItem) {
	if msg.thread_id > 0 || !msg.is_deleted {
		return
	}
	chat_id, deleted_id := msg.chat_id, msg.id
	pending := ApiMsg{ id: deleted_id, time: chat_list_time_pending }
	dm := replace_list_message_after_delete(mut a.dms, chat_id, deleted_id, false, pending)
	if !dm && !replace_list_message_after_delete(mut a.channels, chat_id, deleted_id, false, pending) {
		return
	}
	gen := a.session_gen
	api := a.api
	spawn fn [gen, api, chat_id, deleted_id, dm] () {
		page := api.messages(chat_id, deleted_id, false) or { return }
		latest := if page.len > 0 { page.last() } else { ApiMsg{ id: deleted_id } }
		post(gen, fn [latest, chat_id, deleted_id, dm] (mut a App) {
			if dm {
				replace_list_message_after_delete(mut a.dms, chat_id, deleted_id, true, latest)
			} else {
				replace_list_message_after_delete(mut a.channels, chat_id, deleted_id, true, latest)
			}
		})
	}()
}

fn replace_list_message_after_delete(mut chats []ChatItem, chat_id int, deleted_id int, pending bool, latest ApiMsg) bool {
	for i, chat in chats {
		if chat.id == chat_id && chat.last_msg_id == deleted_id
			&& (if pending { chat.last_message_time == chat_list_time_pending } else { chat.last_message_time > 0 }) {
			chats[i] = ChatItem{ ...chat, last_msg_id: latest.id, last_message_time: latest.time }
			return true
		}
	}
	return false
}

// Confirmed messages are ordered by id, followed by the local outbox.
fn insert_live_message(mut a App, msg MsgItem, own bool) bool {
	lo := message_index(a.msgs, msg.id)
	exists := lo < a.msgs.len && a.msgs[lo].id == msg.id
	if own && msg.client_id != '' {
		for i := a.msgs.len - 1; i >= lo && a.msgs[i].id == 0; i-- {
			if a.msgs[i].client_id == msg.client_id {
				if exists {
					a.msgs.delete(i)
					a.transcript_layout.invalidate_from(i)
					return true
				}
				if i == lo {
					a.msgs[i] = msg
					a.transcript_layout.invalidate_from(lo)
					return true
				}
				a.msgs.delete(i)
				break
			}
		}
	}
	if exists {
		return false
	}
	a.msgs.insert(lo, msg)
	a.transcript_layout.invalidate_from(lo)
	return true
}

fn message_index(msgs []MsgItem, message_id int) int {
	mut lo := 0
	mut hi := msgs.len
	for lo < hi {
		mid := lo + (hi - lo) / 2
		id := msgs[mid].id
		if id > 0 && id < message_id {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo
}

// ── Crypto on workers ─────────────────────────────────────────────

fn (mut c Crypto) fetch(chat_id int, before int) ![]MsgItem {
	raw := c.api.messages(chat_id, before, c.is_admin)!
	mut tried := map[string]bool{}
	mut out := []MsgItem{cap: raw.len}
	for m in raw {
		out << c.decrypt_item(m, mut tried)
	}
	return out
}

fn (mut c Crypto) message_plaintext(m ApiMsg, mut tried map[string]bool) !string {
	if !is_encrypted_text(m.text) {
		return m.text.replace('&lt;', '<').replace('&gt;', '>').replace('&amp;', '&')
	}
	key := c.chat_key(m.chat_id, message_epoch(m.text), mut tried) or {
		return error('[encrypted message]')
	}
	return decrypt_message(m.text, key) or { return error('[could not decrypt message]') }
}

fn (mut c Crypto) decrypt_item(m ApiMsg, mut tried map[string]bool) MsgItem {
	mut decrypt_failed := false
	text := c.message_plaintext(m, mut tried) or {
		decrypt_failed = true
		err.msg()
	}
	item := MsgItem{
		...msg_item(m, text)
		decrypt_failed: decrypt_failed
	}
	return if m.user_id == c.user_id {
		MsgItem{
			...item
			state: .sent
		}
	} else {
		item
	}
}

// read_up_to is the highest message id another member has read in a chat.
fn (mut c Crypto) read_up_to(chat ChatItem) int {
	reads := c.api.reads(chat) or { return 0 }
	mut max := 0
	for r in reads {
		if r.user_id != c.user_id && r.message_id > max {
			max = r.message_id
		}
	}
	return max
}

// msg_item makes a transcript entry from a message and its plaintext,
// recognizing file messages.
fn msg_item(m ApiMsg, text string) MsgItem {
	file := parse_file_message(text) or { forwarded_media_file(text) }
	body := if m.call_duration_ms > 0 { text.replace_once('Call ended', tr('Call ended')) } else { text }
	return MsgItem{
		bot_keyboard: message_bot_keyboard(m)
		id:          m.id
		user:        m.user
		user_id:     m.user_id
		time:        m.time
		chat_id:     m.chat_id
		text:        if file.id > 0 { file_row_text(file) } else { body }
		call_duration_ms: m.call_duration_ms
		file:        if m.is_deleted { FileInfo{} } else { file }
		client_id:   m.client_id
		reply_to_id: m.reply_to_id
		thread_id: m.thread_id
		thread_reply_count: m.thread_reply_count
		revision:    m.revision
		edited_at:   m.edited_at
		pinned_at:   m.pinned_at
		is_deleted:  m.is_deleted
		reactions:   m.reactions

		author_display_name:  m.author_display_name
		author_is_premium:    m.author_is_premium
		author_premium_emoji: m.author_premium_emoji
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
fn (mut c Crypto) current_key(chat ChatItem) !([]u8, int) {
	chat_id := chat.id
	if epoch := c.keys.send_epoch(chat_id) {
		if key := c.keys.get('${chat_id}:${epoch}') {
			return key, epoch
		}
	}
	me := '${c.user_id}'
	for attempt in 0 .. 3 {
		info := c.api.chat_encryption(chat_id)!
		mut key_map := json2.decode[map[string]string](if info.enc_keys == '' {
			'{}'
		} else {
			info.enc_keys
		}) or { map[string]string{} }
		cache_id := '${chat_id}:${info.enc_epoch}'
		raw := if wrapped := key_map[me] {
			c.keys.get(cache_id) or { rsa_unwrap(c.key, wrapped)! }
		} else if key_map.len > 0 {
			return error('this conversation has not shared its key with you yet')
		} else {
			random_bytes(32)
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
		c.keys.set(cache_id, raw)
		// A one-to-one DM has two fixed recipients. Once both have a
		// wrapped key, sending can go straight to the epoch-validated POST.
		if chat.can_call && chat.server_id == 0 && key_map.len == 2 {
			c.keys.remember_send_epoch(chat_id, info.enc_epoch)
		}
		return raw, info.enc_epoch
	}
	return error('chat keys changed, try again')
}

fn (mut c Crypto) send(chat ChatItem, text string, client_id string, reply_to_id int) !MsgItem {
	return c.send_with_bridge_text(chat, text, '', client_id, reply_to_id)
}

// DMs encrypt before posting and retry on key changes. Bridged attachments
// can carry a display label for the external service.
fn (mut c Crypto) send_with_bridge_text(chat ChatItem, text string, bridge_text string, client_id string, reply_to_id int) !MsgItem {
	api := c.api
	return c.write_message(chat, text, fn [api, chat, bridge_text, client_id, reply_to_id] (body string) !ApiMsg {
		return post_chat_message(api, chat, body, bridge_text, client_id, reply_to_id)
	})
}

fn (mut c Crypto) write_message(chat ChatItem, text string, write fn (string) !ApiMsg) !MsgItem {
	if !chat.is_dm || chat.bot_id > 0 {
		msg := write(text)!
		return MsgItem{
			...msg_item(msg, text)
			state: .sent
		}
	}
	for attempt := 0; true; attempt++ {
		key, epoch := c.current_key(chat)!
		body := encrypt_message(text, key, epoch)!
		msg := write(body) or {
			if err.code() == 409 {
				c.keys.forget_send_epoch(chat.id, epoch)
				if attempt < 2 {
					continue
				}
			}
			return err
		}
		return MsgItem{
			...msg_item(msg, text)
			state: .sent
		}
	}
	return error('unreachable')
}

fn post_chat_message(api Api, chat ChatItem, body string, bridge_text string, client_id string, reply_to_id int) !ApiMsg {
	if chat.thread_id == 0 && chat.bridged && bridge_text != '' {
		return api.send_bridged_message(chat.id, BridgedMessageRequest{
			text:        body
			client_id:   client_id
			bridge_text: bridge_text
			reply_to_id: reply_to_id
		})
	}
	return api.send_message(chat.id, NewMessageRequest{
		text:        body
		client_id:   client_id
		reply_to_id: reply_to_id
		thread_id:   chat.thread_id
	})
}
