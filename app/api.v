// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import encoding.base64
import x.json2

// Production goes through app.volt.im, the regional entry point that reaches
// the server without Cloudflare. `-d volt_dev` talks to a local server.
const base_url = $if volt_dev ? { 'http://localhost:8077' } $else { 'https://app.volt.im' }
const api_url = base_url + '/api'
const ws_url = $if volt_dev ? { 'ws://localhost:8087' } $else { 'wss://app.volt.im/ws' }
const ws_ping_seconds = 20

// HttpResult is what a transport (transport_default.v, transport_ios.v)
// returns for one request.
struct HttpResult {
	status int
	body   string
}

// PreviewHttpResult is one hop of a link preview fetch.
struct PreviewHttpResult {
	status       int
	body         string
	content_type string
	location     string
}

// The server answers a large upload only after it has parsed and stored the
// whole body; a 20 MiB video can take longer than a normal request timeout.
const http_timeout_seconds_default = 30
const http_timeout_seconds_upload = 180
const http_upload_body_bytes = 1024 * 1024

fn http_timeout_seconds(body_len int) int {
	return if body_len >= http_upload_body_bytes {
		http_timeout_seconds_upload
	} else {
		http_timeout_seconds_default
	}
}

struct ApiError {
	status string
	text   string
	error  string
}

struct AuthResponse {
	token string
	error string
}

struct MeResponse {
	name         string
	id           string
	display_name string
}

struct DisplayNameResponse {
	display_name string
}

struct MobileMessageAlignment {
	mobile_messages_left bool
}

struct EncryptionMe {
	user_id               int
	is_admin              bool
	enc_public_key        string
	enc_private_key       string
	enc_key_salt          string
	enc_uses_separate_key bool
}

struct EncryptionUser {
	id             int
	name           string
	enc_public_key string
}

struct ChatEncryptionInfo {
	chat_id         int
	enc_keys        string
	enc_epoch       int
	enc_key_history string
	users           []EncryptionUser
}

struct ApiChat {
	bot_id            int
	id                int
	server_id         int
	read_only         bool
	user1_id          int
	user2_id          int
	name              string
	contact_user_id   int
	contact_nickname  string
	contact_display_name string
	nr_unread         int
	last_msg_time     int
	last_msg_id       int
	last_message_time i64
	is_partner_online bool
	discord_bridge_id string
	tg_bridge_id      string
}

struct ApiServer {
	creator_id   int
	id           int
	name         string
	long_name    string
	nr_unread    int
	is_community bool
}

struct ApiMsg {
	bot_keyboard string
	via_bot_id  int // set on inline bot results a user sent, with the bot's buttons
	id          int
	user        string
	user_id     int
	time        i64
	chat_id     int
	text        string
	call_duration_ms i64
	is_dm       bool
	server_id   int
	client_id   string // The sender's id for it, echoed back to the sender.
	reply_to_id int
	thread_id int
	thread_reply_count int
	revision    int
	edited_at   i64
	pinned_at   i64
	is_deleted  bool
	reactions   []ApiReaction

	author_display_name  string
	author_is_premium    bool
	author_premium_emoji string
}

struct ApiChatHistory {
	cleared_id  int
	messages    []ApiMsg
	next_before int
}

struct ApiReaction {
	name     string
	count    int
	user_ids []int
}

struct ApiThreadClear {
	event        string
	conversation ApiThreadClearBoundary
}

struct ApiThreadClearBoundary {
	chat_id    int
	cleared_id int
}

fn parse_thread_clear(frame string) ?ApiThreadClear {
	if !frame.contains('"event":"conversation_state"') {
		return none
	}
	ev := json2.decode[ApiThreadClear](frame) or { return none }
	if ev.event != 'conversation_state' || ev.conversation.chat_id <= 0 || ev.conversation.cleared_id <= 0 {
		return none
	}
	return ev
}

struct ApiMessageChange {
	event   string
	chat_id int
	message ApiMsg
}

// ApiRead is a member's read cursor in a chat: the last message id they read.
struct ApiRead {
	user_id    int
	message_id int
}

// ApiReadEvent is the socket's `read` event.
struct ApiReadEvent {
	event      string
	chat_id    int
	thread_id  int
	user_id    int
	message_id int
}

// Api is a session's view of the REST API. It is a value so workers can carry
// their own copy.
struct Api {
	token string
}

// app.volt.im's nginx forwards only its own host cookie; volt.im and the
// local server read `token`.
fn (api Api) cookie() string {
	return 'token=${api.token}; __Host-volt-token=${api.token}'
}

fn (api Api) request(method string, path string, body string) !string {
	resp := http_request(method, api_url + path, api.cookie(), body) or {
		return error('Network error: ${err.msg()}')
	}
	// The HTTP status rides along as the error code: 409 asks to encrypt
	// again with fresh chat keys, 410 is an erased file.
	if resp.status == 401 {
		return error_with_code('not authorized', 401)
	}
	if resp.status >= 400 {
		e := json2.decode[ApiError](resp.body) or { ApiError{} }
		msg := if e.text != '' {
			e.text
		} else if e.error != '' {
			e.error
		} else {
			'HTTP ${resp.status}'
		}
		return error_with_code(msg, resp.status)
	}
	return resp.body
}

fn (api Api) get[T](path string) !T {
	return json2.decode[T](api.request('GET', path, '')!)!
}

fn (api Api) post[T](path string, body string) !T {
	return json2.decode[T](api.request('POST', path, body)!)!
}

fn login_request(username string, password string) !string {
	body := json2.encode({
		'username': username
		'password': password
	})
	resp := http_request('POST', api_url + '/auth', '', body) or {
		return error('Network error: ${err.msg()}')
	}
	r := json2.decode[AuthResponse](resp.body) or { return error('Unexpected server response') }
	if r.token == '' {
		return error(match r.error {
			'bad credentials' { 'Wrong username or password' }
			'banned' { 'This account is banned' }
			'' { 'Login failed (HTTP ${resp.status})' }
			else { r.error }
		})
	}
	return r.token
}

fn (api Api) me() !MeResponse {
	return api.get[MeResponse]('/me')
}

fn (api Api) display_name(change ?string) !string {
	if name := change {
		response := api.post[DisplayNameResponse]('/me/display-name', json2.encode(DisplayNameResponse{
			display_name: name
		}))!
		return response.display_name
	}
	me := api.me()!
	return me.display_name
}

fn (api Api) message_alignment() !MobileMessageAlignment {
	return api.get[MobileMessageAlignment]('/me/message-alignment')
}

fn (api Api) set_message_alignment(left bool) !MobileMessageAlignment {
	body := json2.encode(MobileMessageAlignment{ mobile_messages_left: left })
	return api.post[MobileMessageAlignment]('/me/message-alignment', body)
}

struct ChatAppearance {
	hide_chat_avatars   ?bool
	interface_font      string
	color               string
	bubble_transparency int
}

struct ChatAppearanceChange {
	hide_chat_avatars   ?bool
	interface_font      ?string
	color               ?string
	bubble_transparency ?int
}

fn (api Api) chat_appearance() !ChatAppearance {
	return api.get[ChatAppearance]('/me/chat-appearance')
}

fn (api Api) save_chat_appearance(change ChatAppearanceChange) !ChatAppearance {
	return json2.decode[ChatAppearance](api.request('PATCH', '/me/chat-appearance',
		json2.encode(change))!)!
}

struct ChatWallpaperData {
	data string
}

fn (api Api) chat_wallpaper() ![]u8 {
	reply := api.get[ChatWallpaperData]('/me/chat-wallpaper')!
	if reply.data.len > 4 * ((wallpaper_limit + 2) / 3) {
		return error('Chat wallpaper is too large')
	}
	return base64.decode(reply.data)
}

fn (api Api) save_chat_wallpaper(data []u8) ! {
	if data.len == 0 {
		api.request('DELETE', '/me/chat-wallpaper', '')!
		return
	}
	api.request('PUT', '/me/chat-wallpaper', json2.encode(ChatWallpaperData{
		data: base64.encode(data)
	}))!
}

fn (api Api) encryption_me() !EncryptionMe {
	return api.get[EncryptionMe]('/me/encryption')
}

fn (api Api) dm_chats() ![]ApiChat {
	return api.get[[]ApiChat]('/me/chats')
}

struct ContactNickname {
	nickname string
}

fn (api Api) rename_contact(user_id int, nickname string) !string {
	body := json2.encode(ContactNickname{ nickname: nickname })
	response := api.request('PUT', '/contacts/${user_id}/nickname', body)!
	return (json2.decode[ContactNickname](response)!).nickname
}

fn (api Api) servers() ![]ApiServer {
	return api.get[[]ApiServer]('/servers')
}

fn (api Api) server_chats(server_id int) ![]ApiChat {
	return api.get[[]ApiChat]('/servers/${server_id}/chats')
}

fn message_page_query(before int, include_deleted bool) string {
	return '?before=${before}' + if include_deleted { '&include_deleted_content=true' } else { '' }
}

fn (api Api) messages(chat_id int, before int, include_deleted bool) ![]ApiMsg {
	query := message_page_query(before, include_deleted)
	return api.get[[]ApiMsg]('/chats/${chat_id}/messages${query}')
}

fn (api Api) chat_history(chat_id int, before int) !ApiChatHistory {
	query := if before > 0 { '?before=${before}' } else { '' }
	return api.get[ApiChatHistory]('/chats/${chat_id}/history${query}')
}

fn (api Api) reply_source(chat_id int, message_id int) !ApiMsg {
	return api.get[ApiMsg]('/chats/${chat_id}/messages/${message_id}?include_deleted=true')
}

fn (api Api) deleted_message(chat_id int, message_id int) !ApiMsg {
	return api.get[ApiMsg]('/chats/${chat_id}/messages/${message_id}?include_deleted_content=true')
}

fn (api Api) toggle_reaction(chat_id int, message_id int, emoji string) !ApiMsg {
	return api.post[ApiMsg]('/chats/${chat_id}/messages/${message_id}/reactions',
		json2.encode({
			'emoji': emoji
		}))
}

fn (api Api) reads(chat ChatItem) ![]ApiRead {
	return api.get[[]ApiRead]('/chats/${chat.id}/reads?thread_id=${chat.thread_id}')
}

fn (api Api) mark_read(chat ChatItem, message_id int) ! {
	api.request('POST', '/chats/${chat.id}/read',
		'{"message_id":${message_id},"thread_id":${chat.thread_id}}')!
}

fn (api Api) chat_encryption(chat_id int) !ChatEncryptionInfo {
	return api.get[ChatEncryptionInfo]('/chats/${chat_id}/encryption')
}

struct ChatKeysRequest {
	enc_keys      string
	expected_keys string
	enc_epoch     int
}

fn (api Api) save_chat_keys(chat_id int, keys map[string]string, info ChatEncryptionInfo) ! {
	body := json2.encode(ChatKeysRequest{
		enc_keys:      json2.encode(keys)
		expected_keys: info.enc_keys
		enc_epoch:     info.enc_epoch
	})
	api.request('POST', '/chats/${chat_id}/encryption', body)!
}

struct NewMessageRequest {
	text        string
	client_id   string
	reply_to_id int
	thread_id int
}

// Bridged attachments can include a display label for Discord or Telegram.
struct BridgedMessageRequest {
	text        string
	client_id   string
	bridge_text string
	reply_to_id int
}

fn (api Api) send_message(chat_id int, req NewMessageRequest) !ApiMsg {
	return api.post[ApiMsg]('/chats/${chat_id}/messages', json2.encode(req))
}

fn (api Api) send_bridged_message(chat_id int, req BridgedMessageRequest) !ApiMsg {
	return api.post[ApiMsg]('/chats/${chat_id}/messages', json2.encode(req))
}

fn (api Api) edit_message(chat_id int, message_id int, text string) !ApiMsg {
	body := json2.encode({'text': text})
	return json2.decode[ApiMsg](api.request('PATCH', '/chats/${chat_id}/messages/${message_id}',
		body)!)!
}

struct ApiDeletion {
	status  string
	message ApiMsg
}

fn (api Api) delete_message(chat_id int, message_id int, include_deleted bool) !ApiMsg {
	query := if include_deleted { '?include_deleted_content=true' } else { '' }
	response := api.request('DELETE', '/chats/${chat_id}/messages/${message_id}${query}', '')!
	result := json2.decode[ApiDeletion](response)!
	if result.status != 'ok' {
		return error('Message deletion was not confirmed')
	}
	return result.message
}

// ── Files ─────────────────────────────────────────────────────────

enum FileUploadKind {
	attachment
	music
	video
}

struct FileUploadRequest {
	data      string
	ephemeral bool
	music     bool @[omitempty]
}

struct FileUploadResponse {
	id int
}

struct FileDataResponse {
	data string
}

struct FileSeenResponse {
	removed bool
}

// upload_file stores file data and returns its id. The
// server counts the uploader as holding a copy of an ephemeral file.
fn (api Api) upload_file(chat_id int, data string, ephemeral bool, kind FileUploadKind) !int {
	mut body := json2.encode(FileUploadRequest{
		data:      data
		ephemeral: ephemeral
		music:     kind == .music
	})
	path := if kind == .video { '/chats/${chat_id}/files/video' } else { '/chats/${chat_id}/files' }
	resp := api.post[FileUploadResponse](path, body)
	unsafe { body.free() }
	r := resp!
	if r.id <= 0 {
		return error('the server did not store the file')
	}
	return r.id
}

// download_file returns file data; an erased ephemeral file
// fails with code 410.
fn (api Api) download_file(chat_id int, file_id int) !string {
	return api.download_file_data('/chats/${chat_id}/files/${file_id}')
}

fn (api Api) download_file_data(path string) !string {
	mut body := api.request('GET', path, '')!
	r := json2.decode[FileDataResponse](body) or {
		unsafe { body.free() }
		return err
	}
	unsafe { body.free() }
	return r.data
}

// file_seen tells the server this device keeps its own copy of an ephemeral
// file. It reports whether that was the last copy the server waited for.
fn (api Api) file_seen(chat_id int, file_id int) !bool {
	return api.post[FileSeenResponse]('/chats/${chat_id}/files/${file_id}/seen', '{}')!.removed
}

// ── Live updates ──────────────────────────────────────────────────

// run_socket (in the transport files) keeps a WebSocket open until `alive`
// reports false, calling on_open on each connection and reconnecting with a
// growing delay.

// parse_read_event picks `read` events out of the socket's frames.
fn parse_read_event(frame string) ?ApiReadEvent {
	if !frame.starts_with('{') || (!frame.contains('"event":"read"') && !frame.contains('"event":"thread_read"')) {
		return none
	}
	ev := json2.decode[ApiReadEvent](frame) or { return none }
	if ev.event !in ['read', 'thread_read'] || (ev.event == 'thread_read') != (ev.thread_id > 0)
		|| ev.chat_id <= 0 || ev.message_id <= 0 {
		return none
	}
	return ev
}

fn parse_message_change(frame string) ?ApiMessageChange {
	if !frame.contains('"event":"message_updated"') && !frame.contains('"event":"message_deleted"') {
		return none
	}
	ev := json2.decode[ApiMessageChange](frame) or { return none }
	if ev.event !in ['message_updated', 'message_deleted'] || ev.chat_id <= 0
		|| ev.message.chat_id != ev.chat_id || ev.message.id <= 0
		|| (ev.event == 'message_updated' && ev.message.revision == 0) {
		return none
	}
	return ev
}

// parse_live_message picks new chat messages out of the socket's frames;
// friend requests, call signals and protocol events are other shapes.
fn parse_live_message(frame string) ?ApiMsg {
	if frame.contains('"event":"thread_message"') {
		ev := json2.decode[ApiMessageChange](frame) or { return none }
		if ev.event == 'thread_message' && ev.message.thread_id > 0 && ev.message.id > 0
			&& ev.message.user != '' && ev.chat_id > 0 && ev.message.chat_id == ev.chat_id {
			return ev.message
		}
		return none
	}
	if !frame.starts_with('{') || frame.contains('"call_type"') {
		return none
	}
	msg := json2.decode[ApiMsg](frame) or { return none }
	if msg.id <= 0 || msg.chat_id <= 0 || msg.user == '' {
		return none
	}
	return msg
}
