// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import os
import encoding.base64
import x.json2

// Attachments. File messages carry a `volt:file:v1:` JSON manifest; the
// bytes live at /api/chats/:id/files/:file. Ephemeral
// images (pasted into a private conversation) are erased from the server once
// every participant has acknowledged a copy, so each device keeps its own
// under images/ in the data directory and shows it from there.

const file_prefix = 'volt:file:v1:'
const plain_file_prefix = 'plain:v1:'
const max_image_bytes = 4 * 1024 * 1024
const max_video_bytes = 20 * 1024 * 1024
// Downloads are checked against more than the upload limit, as static/chat.js
// does, so a slightly larger image from another client still shows.
const max_download_bytes = 6 * 1024 * 1024
const music_mime = 'audio/mpeg'
const video_mime = 'video/mp4'
const image_mimes = ['image/png', 'image/jpeg', 'image/gif', 'image/webp']
// The largest an image is drawn in the transcript, in points.
const image_max_w = 280.0
const image_max_h = 320.0
const image_min_side = 24.0

// FileInfo is a file message's manifest. Older messages lack mime and
// ephemeral. Music can also use chunked uploads.
struct FileInfo {
	id          int
	name        string
	size        int
	width       int
	height      int
	is_image    bool
	mime        string
	ephemeral   bool
	chunked     bool
	digest      string
	blurred     bool
	is_video    bool
	is_circle   bool
	is_voice    bool
	is_music    bool
	title       string
	artist      string
	duration_ms int
}

// FileManifest is what this app writes, in the web client's field order.
struct FileManifest {
	id          int
	name        string
	size        int
	width       int
	height      int
	is_image    bool
	mime        string
	ephemeral   bool
	chunked     bool @[omitempty]
	digest      string @[omitempty]
	blurred     bool @[omitempty]
	is_video    bool @[omitempty]
	is_circle   bool @[omitempty]
	is_voice    bool @[omitempty]
	is_music    bool @[omitempty]
	title       string @[omitempty]
	artist      string @[omitempty]
	duration_ms int  @[omitempty]
}

fn parse_file_message(text string) ?FileInfo {
	if !text.starts_with(file_prefix) {
		return none
	}
	info := json2.decode[FileInfo](text[file_prefix.len..]) or { return none }
	if info.id <= 0 {
		return none
	}
	return info
}

fn file_message_text(m FileManifest) string {
	return file_prefix + json2.encode(m)
}

// shows_inline is whether a file message is drawn as an image rather than a
// "[File: name]" row.
fn (f FileInfo) shows_inline() bool {
	if f.id <= 0 || (!f.is_image && !f.blurred) || f.chunked {
		return false
	}
	mime := f.declared_mime()
	return mime == '' || mime in image_mimes
}

// declared_mime is the manifest's type, or one guessed from the name when an
// older message has none.
fn (f FileInfo) is_video_message() bool {
	return f.id > 0 && (f.is_video || f.blurred) && f.mime == video_mime && !f.chunked
}

fn (f FileInfo) declared_mime() string {
	if f.mime != '' {
		return f.mime.to_lower()
	}
	return match os.file_ext(f.name).to_lower() {
		'.png' { 'image/png' }
		'.jpg', '.jpeg' { 'image/jpeg' }
		'.gif' { 'image/gif' }
		'.webp' { 'image/webp' }
		else { '' }
	}
}

// file_row_text is what a file message shows as text: a placeholder for an
// image, the file's name otherwise.
fn file_row_text(f FileInfo) string {
	return attachment_text(f, .english)
}

fn attachment_text(f FileInfo, language InterfaceLanguage) string {
	if f.is_video_message() {
		return translated(if f.blurred { '[Blurred video]' } else { '[Video]' }, language)
	}
	if f.is_music_message() {
		return if f.title != '' { f.title } else { f.name }
	}
	if f.is_voice_message() {
		return translated('Voice message', language)
	}
	if f.shows_inline() {
		return translated(if f.blurred { '[Blurred image]' } else { '[Image]' }, language)
	}
	name := if f.name.trim_space() != '' { f.name } else { translated('file', language) }
	return translated('[File: {name}]', language).replace('{name}', name)
}

// sniff_image_mime names an image type from its first bytes. The bytes, not
// the manifest, decide what a downloaded file is saved and drawn as.
fn sniff_image_mime(b []u8) string {
	if b.len >= 8 && b[0] == 0x89 && b[1] == `P` && b[2] == `N` && b[3] == `G` && b[4] == 0x0d
		&& b[5] == 0x0a && b[6] == 0x1a && b[7] == 0x0a {
		return 'image/png'
	}
	if b.len >= 3 && b[0] == 0xff && b[1] == 0xd8 && b[2] == 0xff {
		return 'image/jpeg'
	}
	if b.len >= 6 && b[0] == `G` && b[1] == `I` && b[2] == `F` && b[3] == `8` {
		return 'image/gif'
	}
	if b.len >= 12 && b[0] == `R` && b[1] == `I` && b[2] == `F` && b[3] == `F` && b[8] == `W`
		&& b[9] == `E` && b[10] == `B` && b[11] == `P` {
		return 'image/webp'
	}
	return ''
}

fn is_mp4(bytes []u8) bool {
	return bytes.len >= 12 && bytes[4] == `f` && bytes[5] == `t` && bytes[6] == `y` && bytes[7] == `p`
}

fn mime_ext(mime string) string {
	return match mime {
		'image/png' { 'png' }
		'image/jpeg' { 'jpg' }
		'image/gif' { 'gif' }
		'image/webp' { 'webp' }
		video_mime { 'mp4' }
		else { 'bin' }
	}
}

// image_display_size fits an image of w x h pixels into the transcript: never
// wider than max_w or taller than image_max_h, never enlarged. An unknown size
// gets a placeholder box until the image arrives.
fn image_display_size(w f64, h f64, max_w f64) (f64, f64) {
	limit_w := if max_w < image_max_w { max_w } else { image_max_w }
	if w <= 0 || h <= 0 {
		return limit_w, 160.0
	}
	mut scale := 1.0
	if w * scale > limit_w {
		scale = limit_w / w
	}
	if h * scale > image_max_h {
		scale = image_max_h / h
	}
	dw := w * scale
	dh := h * scale
	return if dw < image_min_side { image_min_side } else { dw }, if dh < image_min_side {
		image_min_side
	} else {
		dh
	}
}

// ── Local copies ──────────────────────────────────────────────────

fn images_dir() string {
	return os.join_path(platform_data_dir(), 'images')
}

fn videos_dir(user_id int) string {
	return os.join_path(platform_data_dir(), 'videos', user_id.str())
}

// Voice messages in private conversations are erased from the server once
// every participant downloaded them, so each device keeps its own copy.
fn local_voice_path(user_id int, chat_id int, file_id int) string {
	return os.join_path(platform_data_dir(), 'voice', user_id.str(), '${chat_id}_${file_id}.wav')
}

fn local_image_name(chat_id int, file_id int, mime string) string {
	return '${chat_id}_${file_id}.${mime_ext(mime)}'
}

fn acked_marker_name(chat_id int, file_id int) string {
	return '${chat_id}_${file_id}.seen'
}

// find_local_image looks for a stored copy under any image extension: the
// type is only known for sure once the bytes have been read.
fn find_local_image(dir string, chat_id int, file_id int) ?string {
	for mime in image_mimes {
		path := os.join_path(dir, local_image_name(chat_id, file_id, mime))
		if os.is_file(path) {
			return path
		}
	}
	return none
}

// write_private_file writes bytes readable only by this app, through a
// temporary file so a reader (the renderer caches images by path) never sees
// half of it.
fn write_private_file(path string, bytes []u8) ! {
	os.mkdir_all(os.dir(path))!
	tmp := path + '.tmp'
	mut f := os.open_file(tmp, 'w', 0o600)!
	f.write(bytes) or {
		f.close()
		os.rm(tmp) or {}
		return err
	}
	f.close()
	os.chmod(tmp, 0o600) or {}
	os.mv(tmp, path)!
}

fn is_image_acked(dir string, chat_id int, file_id int) bool {
	return os.is_file(os.join_path(dir, acked_marker_name(chat_id, file_id)))
}

// mark_image_acked remembers that the server was told this device keeps the
// image, so it is not told again on every launch.
fn mark_image_acked(dir string, chat_id int, file_id int) {
	write_private_file(os.join_path(dir, acked_marker_name(chat_id, file_id)), []u8{}) or {}
}

// Encrypt DM files against the current epoch, including when it changes.
fn (mut c Crypto) upload_chat_file(chat ChatItem, bytes []u8, ephemeral bool, kind FileUploadKind) !int {
	if !chat.is_dm {
		mut encoded := base64.encode(bytes)
		mut data := plain_file_prefix + encoded
		unsafe { encoded.free() }
		response := c.api.upload_file(chat.id, data, ephemeral, kind)
		unsafe { data.free() }
		return response
	}
	for attempt := 0; attempt < 3; attempt++ {
		key, epoch := c.current_key(chat)!
		mut envelope := encrypt_file_data(bytes, key, epoch)!
		response := c.api.upload_file(chat.id, envelope, ephemeral, kind)
		unsafe { envelope.free() }
		return response or {
			if err.code() == 409 {
				c.keys.forget_send_epoch(chat.id, epoch)
				if attempt < 2 {
					continue
				}
			}
			return err
		}
	}
	return error('could not upload file')
}

fn (mut c Crypto) decode_chat_file(chat_id int, data string) ![]u8 {
	if data.starts_with(plain_file_prefix) {
		return base64.decode(data[plain_file_prefix.len..])
	}
	mut tried := map[string]bool{}
	key := c.chat_key(chat_id, envelope_epoch(data), mut tried) or {
		return error('no key for this attachment')
	}
	return decrypt_file_data(data, key)
}
