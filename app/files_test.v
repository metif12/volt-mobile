// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import os
import ui

fn test_parse_file_message_reads_the_manifest() {
	info := parse_file_message('volt:file:v1:{"id":12,"name":"pasted-image.png","size":2048,"width":640,"height":480,"is_image":true,"mime":"image/png","ephemeral":true}') or {
		assert false
		return
	}
	assert info.id == 12
	assert info.name == 'pasted-image.png'
	assert info.size == 2048
	assert info.width == 640
	assert info.height == 480
	assert info.ephemeral
	assert info.shows_inline()
	assert file_row_text(info) == '[Image]'
}

fn test_parse_file_message_handles_older_and_other_files() {
	// No mime or ephemeral: the name gives the type, and it stays on the server.
	old := parse_file_message('volt:file:v1:{"id":3,"name":"cat.JPG","size":10,"is_image":true}') or {
		assert false
		return
	}
	assert !old.ephemeral
	assert old.declared_mime() == 'image/jpeg'
	assert old.shows_inline()
	doc := parse_file_message('volt:file:v1:{"id":4,"name":"notes.pdf","size":10,"is_image":false}') or {
		assert false
		return
	}
	assert !doc.shows_inline()
	assert file_row_text(doc) == '[File: notes.pdf]'
	big := parse_file_message('volt:file:v1:{"id":5,"name":"movie.png","size":99999999,"is_image":true,"chunked":true,"key":"k","digest":"d"}') or {
		assert false
		return
	}
	assert !big.shows_inline()
	assert file_row_text(big) == '[File: movie.png]'
	heic := parse_file_message('volt:file:v1:{"id":6,"name":"a.heic","is_image":true,"mime":"image/heic"}') or {
		assert false
		return
	}
	assert !heic.shows_inline()
}

fn test_parse_file_message_rejects_other_text() {
	assert parse_file_message('hello') == none
	assert parse_file_message('volt:forward:v1:{"sender":"a","text":"b"}') == none
	assert parse_file_message('volt:file:v1:not json') == none
	assert parse_file_message('volt:file:v1:{"id":0,"name":"x"}') == none
}

fn test_file_message_text_round_trips() {
	text := file_message_text(FileManifest{
		id:        9
		name:      'pasted-image.png'
		size:      100
		width:     20
		height:    10
		is_image:  true
		mime:      'image/png'
		ephemeral: true
	})
	assert text == 'volt:file:v1:{"id":9,"name":"pasted-image.png","size":100,"width":20,"height":10,"is_image":true,"mime":"image/png","ephemeral":true}'
	info := parse_file_message(text) or {
		assert false
		return
	}
	assert info.id == 9 && info.ephemeral && info.mime == 'image/png'
}

fn test_msg_item_recognizes_file_messages() {
	m := msg_item(ApiMsg{
		id:      1
		chat_id: 7
	}, 'volt:file:v1:{"id":2,"name":"pasted-image.png","is_image":true,"mime":"image/png"}')
	assert m.file.id == 2
	assert m.text == '[Image]'
	plain := msg_item(ApiMsg{ id: 2 }, 'just text')
	assert plain.file.id == 0
	assert plain.text == 'just text'
}

fn test_blurred_image_manifest_stays_covered_until_revealed() {
	text := file_message_text(FileManifest{ id: 9, name: 'photo.png', mime: 'image/png', blurred: true })
	m := msg_item(ApiMsg{ id: 1, chat_id: 7 }, text)
	assert m.file.shows_inline()
	assert m.file.blurred && !m.file.is_image
	assert m.text == '[Blurred image]'
	mut a := App{ screen: .chat, chat: ChatItem{ id: 7 } }
	frame := ui.rect(0, 0, 180, 120)
	covered := image_message(mut a, m, frame)
	assert covered.id == 'image_reveal:9'
	assert a.images.len == 0
	a.images['7:9'] = ImageState{ status: .ready, path: 'photo.png' }
	assert image_message(mut a, m, frame).id == covered.id
	a.revealed_images[9] = true
	assert image_message(mut a, m, frame).id == 'image:1'
}

fn test_sniff_image_mime() {
	assert sniff_image_mime([u8(0x89), `P`, `N`, `G`, 0x0d, 0x0a, 0x1a, 0x0a, 0]) == 'image/png'
	assert sniff_image_mime([u8(0xff), 0xd8, 0xff, 0xe0]) == 'image/jpeg'
	assert sniff_image_mime('GIF89a...'.bytes()) == 'image/gif'
	assert sniff_image_mime('RIFF\x00\x00\x00\x00WEBPVP8 '.bytes()) == 'image/webp'
	assert sniff_image_mime('<svg>'.bytes()) == ''
	assert sniff_image_mime([]u8{}) == ''
}

fn test_local_image_paths() {
	assert local_image_name(42, 7, 'image/png') == '42_7.png'
	assert local_image_name(42, 7, 'image/jpeg') == '42_7.jpg'
	assert acked_marker_name(42, 7) == '42_7.seen'
	dir := os.join_path(os.temp_dir(), 'volt_images_test_${os.getpid()}')
	defer {
		os.rmdir_all(dir) or {}
	}
	assert find_local_image(dir, 42, 7) == none
	path := os.join_path(dir, local_image_name(42, 7, 'image/gif'))
	write_private_file(path, 'GIF89a'.bytes())!
	assert find_local_image(dir, 42, 7)? == path
	assert os.read_file(path)! == 'GIF89a'
	assert !os.exists(path + '.tmp')
	$if !windows {
		assert os.inode(path).bitmask() & 0o077 == 0
	}
	assert !is_image_acked(dir, 42, 7)
	mark_image_acked(dir, 42, 7)
	assert is_image_acked(dir, 42, 7)
}

fn test_image_display_size() {
	w, h := image_display_size(1000, 500, 300)
	assert w == image_max_w && h == image_max_w / 2
	// Never enlarged.
	w2, h2 := image_display_size(100, 50, 300)
	assert w2 == 100 && h2 == 50
	// Tall images are limited by height.
	w3, h3 := image_display_size(400, 1600, 300)
	assert h3 == image_max_h && w3 == image_max_h / 4
	// Narrow screens limit the width.
	w4, _ := image_display_size(1000, 500, 200)
	assert w4 == 200
	// Unknown size: a placeholder box.
	w5, h5 := image_display_size(0, 0, 300)
	assert w5 == image_max_w && h5 > 0
}

fn test_photo_picker_ignores_results_for_another_request_chat_or_session() {
	for pick in [
		PhotoPick{ request: 1, chat_id: 10, session_gen: 2 },
		PhotoPick{ request: 2, chat_id: 11, session_gen: 2 },
		PhotoPick{ request: 2, chat_id: 10, session_gen: 1 },
	] {
		mut a := App{
			screen:      .chat
			chat:        ChatItem{ id: 10 }
			session_gen: 2
			photo_pick:  pick
		}
		finish_photo_pick(mut a, PhotoResult{ request: 2, problem: 'Unreadable photo' })
		assert a.status == ''
		assert a.photo_pick.request == if pick.request == 2 { 0 } else { pick.request }
	}
}

fn test_file_envelope_round_trip() {
	key := random_bytes(32)
	bytes := []u8{len: 70000, init: u8(index * 7)}
	envelope := encrypt_file_data(bytes, key, 5)!
	assert !envelope.starts_with(e2ee_prefix)
	assert envelope_epoch(envelope) == 5
	assert decrypt_file_data(envelope, key)! == bytes
	if _ := decrypt_file_data(envelope, random_bytes(32)) {
		assert false
	}
}

// The web client encrypts the base64 text of the file, so a file envelope is
// a message envelope (without the prefix) whose plaintext is base64.
fn test_file_envelope_matches_web_format() {
	key := random_bytes(32)
	envelope := encrypt_file_data('hi'.bytes(), key, 2)!
	assert decrypt_message(e2ee_prefix + envelope, key)! == 'aGk='
	web := encrypt_message('aGVsbG8=', key, 3)![e2ee_prefix.len..]
	assert decrypt_file_data(web, key)!.bytestr() == 'hello'
}

fn test_video_manifest_and_mp4_signature() {
	text := file_message_text(FileManifest{
		id:        13
		name:      'video.mp4'
		size:      12
		mime:      video_mime
		ephemeral: true
		is_video:  true
	})
	file := parse_file_message(text) or { panic('invalid video manifest') }
	assert file.is_video_message()
	assert file.ephemeral
	assert !file.shows_inline()
	assert file_row_text(file) == '[Video]'
	assert !(FileInfo{ ...file, chunked: true }).is_video_message()
	assert local_image_name(42, file.id, file.mime) == '42_13.mp4'
	assert is_mp4([u8(0), 0, 0, 24, `f`, `t`, `y`, `p`, `i`, `s`, `o`, `m`])
	assert !is_mp4('not an MP4 file'.bytes())
}

fn test_gallery_filters_unavailable_and_unrevealed_images_in_chat_order() {
	mut a := App{ chat: ChatItem{ id: 7 }, image_viewer: ImageViewer{ key: '7:4' } }
	for id in 1 .. 6 {
		a.msgs << MsgItem{ id: id, chat_id: if id == 5 { 8 } else { 7 }, file: FileInfo{
			id: id
			is_image: true
			blurred: id == 2
		} }
	}
	a.images['7:3'] = ImageState{ status: .removed }
	files, index := gallery_images(a)
	assert files.map(it.id) == [1, 4]
	assert index == 1
	a.revealed_images[2] = true
	shown, selected := gallery_images(a)
	assert shown.map(it.id) == [1, 2, 4]
	assert selected == 2
}

fn test_gallery_navigation_and_preview_window() {
	mut a := App{ screen: .chat, chat: ChatItem{ id: 7 }, bottom_inset: 20 }
	for id in 1 .. 9 {
		a.msgs << MsgItem{ id: id, chat_id: 7, file: FileInfo{ id: id, is_image: true } }
		a.images[image_key(7, id)] = ImageState{ status: .ready, path: '${id}.png' }
	}
	bounds := ui.rect(0, 0, 375, 700)
	open_image(mut a, '7:4')
	view := image_viewer(mut a, bounds, 24)
	assert view.children.filter(it.id.starts_with('image_open:')).map(it.id) == ['image_open:7:3', 'image_open:7:5']
	thumbs := view.children.filter(it.id.starts_with('gallery_thumb:'))
	assert thumbs.len == 5
	assert thumbs[2].action_id == 'image_open:7:4'
	assert thumbs[2].frame.y + thumbs[2].frame.height <= 680
	open_image(mut a, '7:8')
	last := image_viewer(mut a, bounds, 24)
	assert last.children.filter(it.id.starts_with('image_open:')).map(it.id) == ['image_open:7:7']
	assert a.image_viewer.path == '8.png'
}

fn test_circle_roundtrip_and_ordinary_video_fallback() {
	bytes := '0000ftypisom'.bytes()
	manifest := circle_manifest(bytes, 60000, true) or { panic('valid recording') }
	text := file_message_text(FileManifest{ ...manifest, id: 27 })
	file := parse_file_message(text) or { panic('missing manifest') }
	assert file.ephemeral && file.is_circle_message()
	assert file.is_video_message()
	assert file.width == 480 && file.height == 480
	assert file.duration_ms == 60000
	assert !(FileInfo{ ...file, is_circle: false }).is_circle_message()
	assert !(FileInfo{ ...file, is_video: false }).is_circle_message()
	assert !(FileInfo{ ...file, chunked: true }).is_circle_message()
	assert !(FileInfo{ ...file, duration_ms: 60001 }).is_circle_message()
	assert circle_manifest(bytes, 0, false) == none
	assert circle_manifest(bytes, 60001, false) == none
	assert circle_manifest('invalid'.bytes(), 500, false) == none
}

fn test_blurred_video_uses_web_flags_and_requires_reveal_before_download() {
	manifest := FileManifest{ name: 'video.mp4', mime: video_mime, is_video: true, blurred: true }
	msg := msg_item(ApiMsg{ id: 23, chat_id: 7, user: 'Anton' }, media_message_text(manifest, 9))
	assert msg.file.is_video_message() && !msg.file.shows_inline()
	assert msg.file.blurred && !msg.file.is_video && !msg.file.is_image
	assert msg.text == '[Blurred video]'
	assert !(FileInfo{ ...msg.file, chunked: true }).is_video_message()
	mut a := App{ chat: ChatItem{ id: 7 }, msgs: [msg] }
	frame := ui.rect(0, 0, 180, 44)
	assert video_attachment_button(mut a, msg, frame).id == 'image_reveal:9'
	open_video_attachment(mut a, 23)
	assert a.images.len == 0
	a.images['7:9'] = ImageState{ status: .ready, path: 'video.mp4' }
	assert video_attachment_button(mut a, msg, frame).id == 'image_reveal:9'
	a.revealed_images[9] = true
	assert video_attachment_button(mut a, msg, frame).id == 'video:23'
	assert reply_quote(mut a, 'quote', 23, msg, 0, 0, 180).children.last().text == '[Blurred video]'
}

fn test_reply_photo_uses_cache_and_never_exposes_hidden_or_deleted_images() {
	mut a := App{ chat: ChatItem{ id: 7 }, image_workers: max_image_workers }
	raw := ApiMsg{ id: 23, chat_id: 7, user: 'Anton' }
	photo := FileManifest{ name: 'photo.png', mime: 'image/png', is_image: true, ephemeral: true }
	msg := msg_item(raw, media_message_text(photo, 9))
	hidden := msg_item(raw, media_message_text(FileManifest{ ...photo, blurred: true }, 9))
	assert reply_quote(mut a, 'quote', 23, hidden, 0, 0, 180).children.len == 2
	assert media_tile(mut a, hidden, ui.rect(0, 0, 120, 120)).children[0].image_path == ''
	assert a.image_queue.len == 0
	assert reply_quote(mut a, 'quote', 23, msg, 0, 0, 180).children.last().text == '[Image]'
	assert a.image_queue.len == 1
	a.images['7:9'] = ImageState{ status: .ready, path: 'photo.png' }
	for id in ['reply_draft', 'thread_root', 'quote'] {
		quote := reply_quote(mut a, id, 23, msg, 0, 0, 180)
		assert quote.children[0].image_path == 'photo.png'
		assert quote.action_id == 'reply_jump:23'
	}
	assert !a.images['7:9'].acking
	a.revealed_images[9] = true
	assert reply_quote(mut a, 'quote', 23, hidden, 0, 0, 180).children.len == 2
	deleted := MsgItem{ ...msg, is_deleted: true }
	assert reply_quote(mut a, 'quote', 23, deleted, 0, 0, 180).children.len == 2
}
