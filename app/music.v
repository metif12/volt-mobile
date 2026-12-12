// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import crypto.sha256
import encoding.base64
import math
import os
import rand
import time
import ui
import x.json2

$if ios {
	#include "@DIR/music_ios.h"
}

fn C.volt_android_import_music(path &char, source &char) bool
fn C.volt_ios_music(action &char, path &char, position int) int

const music_limit = 20 * 1024 * 1024
const inline_music_limit = 6 * 1024 * 1024
const music_chunk_size = 1024 * 1024
const music_art_limit = 48 * 1024
const music_cover_size = 320

struct MusicTrack {
	id          string
	name        string
	title       string
	artist      string
	duration_ms int
	chat_id     int
	file_id     int
	chunked     bool @[omitempty]
	format      string @[omitempty]
	size        u64 @[omitempty]
}

struct MusicActivity {
	playback_id string @[omitempty]
	title       string @[omitempty]
	artist      string @[omitempty]
	cover       string @[omitempty]
}

struct MusicProfile {
	serial  int
	user_id int
	name    string
	path    string
	music   MusicActivity
	timer   ui.TimerId
}

struct MusicSend {
	track_id  string
	client_id string
mut:
	file_id int
}

// The order the player continues in after a track ends, as in Telegram:
// through the library once, around the library, or the same track again.
enum MusicRepeat {
	off
	all
	one
}

struct MusicState {
mut:
	queue          []MusicTrack
	index          int = -1
	repeat         MusicRepeat
	repeat_loaded  bool
	tracks         []MusicTrack
	origin         Screen
	share_to_chat  bool
	picking        string
	busy           bool
	status         string
	sharing        MusicSend
	downloads      map[string]ImageStatus
	track          MusicTrack
	playing        bool
	position       int
	timer          ui.TimerId
	publisher      chan bool
	profile        MusicProfile
	profile_serial int
	local_tracks   map[string]MusicTrack
}

fn music_available() bool {
	$if android || ios {
		return true
	} $else {
		return false
	}
}

// An empty source opens the document picker. Android also accepts a shared URI.
fn music_import_native(path string, source string) bool {
	$if android {
		return C.volt_android_import_music(&char(path.str), &char(source.str))
	} $else $if ios {
		return C.volt_ios_music(c'pick', &char(path.str), 0) == 1
	} $else {
		return false
	}
}

fn music_share_available(chat ChatItem) bool {
	return music_available() && chat.private && chat.is_dm && !chat.is_saved && !chat.bridged
		&& chat.bot_id == 0 && chat.contact_user_id > 0
}

fn (f FileInfo) is_music_message() bool {
	return f.id > 0 && f.is_music && f.mime == music_mime && f.ephemeral && f.size > 0
		&& if f.chunked {
			f.size <= music_limit && f.digest.len == 64
				&& f.digest.bytes().all(it.is_digit() || (it >= `a` && it <= `f`))
		} else {
			f.size <= inline_music_limit
		}
}

fn music_dir(user_id int) string {
	return os.join_path(platform_data_dir(), 'music', user_id.str())
}

fn music_path(user_id int, id string) string {
	return os.join_path(music_dir(user_id), id + '.mp3')
}

fn music_audio_path(user_id int, track MusicTrack) string {
	return if track.format == '' { music_path(user_id, track.id) } else { os.join_path(music_dir(user_id), '${track.id}.${track.format}') }
}

fn valid_local_music_format(format string) bool {
	return format in ['mp3', 'm4a', 'aac', 'flac', 'ogg', 'opus', 'wav', 'amr', 'webm']
}

fn (track MusicTrack) can_share() bool {
	return track.format in ['', 'mp3'] && track.size <= music_limit
}

fn music_file_key(chat_id int, file_id int, chunked bool) string {
	return '${chat_id}_${file_id}' + if chunked { '_c' } else { '' }
}

fn valid_music_key(id string) bool {
	return id.len > 0 && id.len <= 40 && id.bytes().all(it.is_digit() || (it >= `a` && it <= `f`)
		|| it in [`_`, `-`])
}

fn read_music_track(user_id int, id string) ?MusicTrack {
	if !valid_music_key(id) {
		return none
	}
	path := music_path(user_id, id)
	raw := os.read_file(path + '.json') or { return none }
	track := json2.decode[MusicTrack](raw) or { return none }
	if track.id != id || track.duration_ms <= 0
		|| (track.format != '' && !valid_local_music_format(track.format))
		|| !os.is_file(music_audio_path(user_id, track)) {
		return none
	}
	return track
}

// ID3 may precede the MPEG frames. Check for a Layer III header after the tag
// before asking the platform decoder to validate and read the track.
fn is_mp3(bytes []u8) bool {
	mut offset := 0
	if bytes.len >= 10 && bytes[..3].bytestr() == 'ID3' {
		offset = 10
		mut size := 0
		for byte in bytes[6..10] {
			if byte > 127 {
				return false
			}
			size = size * 128 + int(byte)
		}
		offset += size
		if bytes[3] == 4 && bytes[5] & 0x10 != 0 {
			offset += 10
		}
	}
	for i := offset; i + 4 <= bytes.len && i - offset < 4096; i++ {
		if bytes[i] == 0xff && bytes[i + 1] & 0xe0 == 0xe0
			&& bytes[i + 1] & 0x18 != 0x08 && bytes[i + 1] & 0x06 == 0x02
			&& bytes[i + 2] >> 4 != 0x0f && bytes[i + 2] & 0x0c != 0x0c {
			return true
		}
	}
	return false
}

fn music_text(text string) string {
	return text.replace('\x00', '').replace('\n', ' ').replace('\r', ' ').trim_space().limit(160)
}

fn save_music_track(path string, name string, chat_id int, file_id int, chunked bool) !MusicTrack {
	mut bytes := os.read_bytes(path)!
	valid := bytes.len <= music_limit && is_mp3(bytes)
	unsafe { bytes.free() }
	if !valid {
		return error('Choose a valid MP3 file')
	}
	tags := ui.audio_metadata(path, path + '.jpg', music_cover_size) or {
		return error('Choose a valid MP3 file')
	}
	track := complete_music_track(MusicTrack{
		id:      os.file_name(path).trim_string_right('.mp3')
		name:    name
		chat_id: chat_id
		file_id: file_id
		chunked: chunked
	}, tags)
	write_private_file(path + '.json', json2.encode(track).bytes())!
	return track
}

fn complete_music_track(track MusicTrack, tags ui.AudioMetadata) MusicTrack {
	safe_name := music_text(os.file_name(track.name))
	title := music_text(if tags.title != '' { tags.title } else { track.title })
	return MusicTrack{
		...track
		name:        if safe_name == '' { if track.format == '' { 'Track.mp3' } else { 'Track.${track.format}' } } else { safe_name }
		title:       if title != '' {
			title
		} else if safe_name.trim_string_right(os.file_ext(safe_name)) != '' {
			safe_name.trim_string_right(os.file_ext(safe_name))
		} else {
			'Track'
		}
		artist:      music_text(if tags.artist != '' { tags.artist } else { track.artist })
		duration_ms: tags.duration_ms
	}
}

fn discard_music_import(path string) {
	for suffix in ['', '.jpg', '.result', '.result-tmp'] {
		os.rm(path + suffix) or {}
	}
}

fn load_music_library(mut a App) {
	a.music.tracks = []
	for name in os.ls(music_dir(a.user_id)) or { []string{} } {
		if !name.ends_with('.mp3.json') {
			continue
		}
		if track := read_music_track(a.user_id, name.trim_string_right('.mp3.json')) {
			a.music.tracks << track
			if track.file_id > 0 && !is_image_acked(music_receipt_dir(a.user_id, track.chunked), track.chat_id, track.file_id) {
				confirm_music(a.api, a.user_id, track)
			}
		}
	}
	a.music.tracks.sort(a.title.to_lower() < b.title.to_lower())
}

fn open_music_library(mut a App) {
	if !music_available() || a.user_id <= 0 || a.screen !in [.home, .chat] {
		return
	}
	show_music_library(mut a, a.screen == .chat)
}

fn show_music_library(mut a App, share_to_chat bool) {
	a.music.origin = a.screen
	a.music.share_to_chat = share_to_chat
	a.music.status = ''
	a.music.sharing = MusicSend{}
	load_music_library(mut a)
	volt_dismiss_keyboard()
	a.screen = .music
}

fn pick_music(mut a App) {
	if a.screen != .music || a.music.picking != '' || a.music.busy {
		return
	}
	start_music_import(mut a, '')
}

fn start_music_import(mut a App, source string) {
	path := music_path(a.user_id, rand.uuid_v4())
	failure := if source == '' { 'Could not open the music picker' } else { 'Could not import track' }
	os.mkdir_all(os.dir(path)) or {
		a.music.status = failure
		return
	}
	if !music_import_native(path, source) {
		a.music.status = failure
		return
	}
	a.music.picking = path
	a.music.status = ''
	poll_music_pick(a.session_gen, path)
}

fn poll_music_pick(gen int, path string) {
	volt_after(0.35, fn [gen, path] () {
		mut a := app()
		result := os.read_file(path + '.result') or {
			poll_music_pick(gen, path)
			return
		}
		if a.session_gen != gen || a.music.picking != path {
			discard_music_import(path)
			return
		}
		a.music.picking = ''
		os.rm(path + '.result') or {}
		if !result.starts_with('name:') {
			discard_music_import(path)
			a.music.status = match result {
				'cancelled' { '' }
				'too-large' { 'Choose an MP3 up to 20 MiB' }
				else { 'Could not import track' }
			}
			volt_refresh()
			return
		}
		a.music.busy = true
		name := result['name:'.len..]
		spawn fn [gen, path, name] () {
			track := save_music_track(path, name, 0, 0, false) or {
				discard_music_import(path)
				post(gen, fn (mut a App) {
					a.music.busy = false
					a.music.status = 'Could not import track. Choose a valid MP3 up to 20 MiB.'
				})
				return
			}
			post(gen, fn [track] (mut a App) {
				a.music.busy = false
				a.music.tracks << track
				a.music.tracks.sort(a.title.to_lower() < b.title.to_lower())
			})
		}()
		volt_refresh()
	})
}

fn share_music(mut a App, id string) {
	if a.screen != .music || !a.music.share_to_chat || !music_share_available(a.chat)
		|| !thread_can_send(a) || a.music.busy || a.music.picking != '' {
		return
	}
	track := read_music_track(a.user_id, id) or { return }
	if !track.can_share() {
		return
	}
	a.music.busy = true
	a.music.status = ''
	if a.music.sharing.track_id != id {
		a.music.sharing = MusicSend{ track_id: id, client_id: rand.uuid_v4() }
	}
	pending := a.music.sharing
	gen := a.session_gen
	chat := a.chat
	reply := a.reply_to_id
	c := a.crypto()
	spawn fn [gen, c, chat, track, pending, reply] () {
		mut cr := c
		mut send := pending
		msg := cr.send_music(chat, track, reply, mut send) or {
			post(gen, fn [send] (mut a App) {
				a.music.busy = false
				a.music.sharing = send
				a.music.status = 'Could not share track. Tap Share to retry.'
			})
			return
		}
		post(gen, fn [chat, msg, reply, track] (mut a App) {
			a.music.busy = false
			a.music.sharing = MusicSend{}
			a.music.local_tracks[music_file_key(chat.id, msg.file.id, msg.file.chunked)] = track
			if a.screen == .music && a.music.share_to_chat && a.chat.id == chat.id {
				a.screen = .chat
				if a.reply_to_id == reply {
					a.reply_to_id = 0
				}
			}
			add_live_message(mut a, msg)
		})
	}()
}

fn (mut c Crypto) send_music(chat ChatItem, track MusicTrack, reply int, mut send MusicSend) !MsgItem {
	path := music_path(c.user_id, track.id)
	if os.file_size(path) > music_limit {
		return error('Track is too large')
	}
	mut bytes := os.read_bytes(path)!
	defer { unsafe { bytes.free() } }
	if bytes.len > music_limit {
		return error('Track is too large')
	}
	chunked := bytes.len > inline_music_limit
	if send.file_id == 0 {
		send.file_id = if chunked {
			c.upload_music_chunks(chat, bytes, send.client_id)!
		} else {
			c.upload_chat_file(chat, bytes, true, .music)!
		}
	}
	ref := music_path(c.user_id, music_file_key(chat.id, send.file_id, chunked)) + '.ref'
	write_private_file(ref, track.id.bytes())!
	manifest := file_message_text(FileManifest{
		id:          send.file_id
		name:        track.name
		size:        bytes.len
		mime:        music_mime
		ephemeral:   true
		is_music:    true
		chunked:     chunked
		digest:      if chunked { sha256.sum(bytes).hex() } else { '' }
		title:       track.title
		artist:      track.artist
		duration_ms: track.duration_ms
	})
	return c.send_with_bridge_text(chat, manifest, '[Music]', send.client_id, reply)
}

fn local_music_message(user_id int, chat_id int, file_id int, chunked bool) ?MusicTrack {
	key := music_file_key(chat_id, file_id, chunked)
	if track := read_music_track(user_id, key) {
		return track
	}
	ref := os.read_file(music_path(user_id, key) + '.ref') or { return none }
	return read_music_track(user_id, ref)
}

fn cached_music_message(mut a App, chat_id int, file_id int, chunked bool) ?MusicTrack {
	key := music_file_key(chat_id, file_id, chunked)
	if track := a.music.local_tracks[key] {
		return if track.id == '' { none } else { track }
	}
	track := local_music_message(a.user_id, chat_id, file_id, chunked) or { MusicTrack{} }
	a.music.local_tracks[key] = track
	return if track.id == '' { none } else { track }
}

fn music_receipt_dir(user_id int, chunked bool) string {
	dir := music_dir(user_id)
	return if chunked { os.join_path(dir, 'upload-receipts') } else { dir }
}

fn confirm_music(api Api, user_id int, track MusicTrack) {
	spawn fn [api, user_id, track] () {
		dir := music_receipt_dir(user_id, track.chunked)
		resource := if track.chunked { 'uploads' } else { 'files' }
		path := '/chats/${track.chat_id}/${resource}/${track.file_id}/seen'
		for attempt in 0 .. 3 {
			if is_image_acked(dir, track.chat_id, track.file_id) {
				return
			}
			if _ := api.post[FileSeenResponse](path, '{}') {
				mark_image_acked(dir, track.chat_id, track.file_id)
				return
			}
			time.sleep(time.second * (attempt + 1))
		}
	}()
}

fn open_music_message(mut a App, id int) {
	if a.screen != .chat || !music_available() {
		return
	}
	for msg in a.msgs {
		if msg.id != id || !msg.file.is_music_message() || msg.is_deleted {
			continue
		}
		if track := cached_music_message(mut a, msg.chat_id, msg.file.id, msg.file.chunked) {
			play_music(mut a, track)
			return
		}
		key := music_file_key(msg.chat_id, msg.file.id, msg.file.chunked)
		if state := a.music.downloads[key] {
			if state in [.loading, .removed] {
				return
			}
		}
		a.music.downloads[key] = .loading
		chat_id := msg.chat_id
		info := msg.file
		gen := a.session_gen
		c := a.crypto()
		spawn fn [c, gen, key, chat_id, info] () {
			mut cr := c
			track := cr.receive_music(chat_id, info, key) or {
				state := if err.code() == 410 { ImageStatus.removed } else { ImageStatus.failed }
				post(gen, fn [key, state] (mut a App) {
					a.music.downloads[key] = state
				})
				return
			}
			confirm_music(cr.api, cr.user_id, track)
			post(gen, fn [key, track] (mut a App) {
				a.music.downloads.delete(key)
				a.music.local_tracks[key] = track
				if !a.music.tracks.any(it.id == track.id) {
					a.music.tracks << track
					a.music.tracks.sort(a.title.to_lower() < b.title.to_lower())
				}
			})
		}()
		return
	}
}

fn (mut c Crypto) receive_music(chat_id int, info FileInfo, key string) !MusicTrack {
	mut bytes := if info.chunked {
		c.download_music_chunks(chat_id, info)!
	} else {
		c.decrypt_music_part(chat_id, '/chats/${chat_id}/files/${info.id}')!
	}
	defer { unsafe { bytes.free() } }
	if bytes.len != info.size || bytes.len > music_limit || !is_mp3(bytes) {
		return error('Invalid MP3 attachment')
	}
	path := music_path(c.user_id, key)
	write_private_file(path, bytes)!
	return save_music_track(path, info.name, chat_id, info.id, info.chunked) or {
		discard_music_import(path)
		return err
	}
}

fn start_music_presence(mut a App) {
	stop_music_presence(mut a)
	stop := chan bool{cap: 1}
	a.music.publisher = stop
	track := a.music.track
	art := music_path(a.user_id, track.id) + '.jpg'
	api := a.api
	spawn fn [api, stop, track, art] () {
		cover := if os.is_file(art) && os.file_size(art) <= music_art_limit {
			base64.encode(os.read_bytes(art) or { []u8{} })
		} else {
			''
		}
		id := rand.uuid_v4()
		body := json2.encode(MusicActivity{ playback_id: id, title: track.title, artist: track.artist, cover: cover })
		identity := json2.encode(MusicActivity{ playback_id: id })
		mut announced := false
		for {
			if !announced {
				if _ := api.request('POST', '/me/music', body) {
					announced = true
				}
			} else {
				api.request('POST', '/me/music?action=heartbeat', identity) or { announced = false }
			}
			select {
				_ := <-stop {
					api.request('POST', '/me/music?action=stop', identity) or {}
					return
				}
				20 * time.second {
				}
			}
		}
	}()
}

fn stop_music_presence(mut a App) {
	if a.music.publisher.cap > 0 {
		a.music.publisher <- true
		a.music.publisher = chan bool{}
	}
}

fn stop_music(mut a App) {
	if a.music.track.id == '' {
		return
	}
	ui.audio_stop()
	stop_music_presence(mut a)
	if a.music.timer != 0 {
		volt_cancel_timer(a.music.timer)
		a.music.timer = 0
	}
	a.music.track = MusicTrack{}
	a.music.queue = []
	a.music.index = -1
	a.music.playing = false
	a.music.position = 0
}

fn music_repeat_path(user_id int) string {
	return os.join_path(music_dir(user_id), 'repeat')
}

fn load_music_repeat(mut a App) {
	if a.music.repeat_loaded {
		return
	}
	a.music.repeat_loaded = true
	a.music.repeat = match (os.read_file(music_repeat_path(a.user_id)) or { '' }).trim_space() {
		'all' { .all }
		'one' { .one }
		else { .off }
	}
}

fn cycle_music_repeat(mut a App) {
	load_music_repeat(mut a)
	a.music.repeat = match a.music.repeat {
		.off { .all }
		.all { .one }
		.one { .off }
	}
	os.write_file(music_repeat_path(a.user_id), a.music.repeat.str()) or {}
	publish_music(a)
}

// The library, in its listed order, is what plays next; a track that is not
// in it plays alone.
fn queue_music(mut a App, track MusicTrack) {
	load_music_repeat(mut a)
	if !a.music.tracks.any(it.id == track.id) {
		load_music_library(mut a)
	}
	a.music.queue = if a.music.tracks.any(it.id == track.id) {
		a.music.tracks.clone()
	} else {
		[track]
	}
	a.music.index = a.music.queue.map(it.id).index(track.id)
}

fn play_music(mut a App, track MusicTrack) {
	if a.call.phase != .idle {
		return
	}
	if a.music.track.id == track.id {
		toggle_music(mut a)
		return
	}
	stop_music(mut a)
	stop_voice_playback(mut a)
	queue_music(mut a, track)
	if !start_music_track(mut a, a.music.index) {
		a.music.queue = []
		a.music.index = -1
		if a.screen == .music {
			a.music.status = 'Could not play track'
		} else {
			a.status = 'Could not play track'
		}
	}
}

// Plays the queue's track at index. ui keeps the system's media controls
// (Android's notification, the iOS lock screen) in step with it.
fn start_music_track(mut a App, index int) bool {
	if index < 0 || index >= a.music.queue.len {
		return false
	}
	track := a.music.queue[index]
	ui.audio_on_event(on_music_event)
	ui.audio_set_labels(
		channel:  tr('Music')
		play:     tr('Play')
		pause:    tr('Pause')
		next:     tr('Next track')
		previous: tr('Previous track')
		close:    tr('Close player')
	)
	if !ui.audio_play(music_audio_path(a.user_id, track)) {
		return false
	}
	changed := a.music.track.id != track.id
	a.music.index = index
	a.music.track = track
	a.music.playing = true
	a.music.position = 0
	publish_music(a)
	if changed || a.music.publisher.cap == 0 {
		start_music_presence(mut a)
	}
	tick_music(mut a)
	return true
}

fn publish_music(a &App) {
	if a.music.track.id == '' {
		return
	}
	cover := music_path(a.user_id, a.music.track.id) + '.jpg'
	ui.audio_set_now_playing(
		title:        a.music.track.title
		artist:       a.music.track.artist
		artwork:      if os.is_file(cover) { cover } else { '' }
		has_next:     a.music.queue.len > 1
		has_previous: true
	)
}

// What follows the current track: the next one in the library, the first
// again when the whole library repeats, or the same one on repeat.
fn music_next_index(index int, count int, repeat MusicRepeat, manual bool) int {
	if count <= 0 || index < 0 {
		return -1
	}
	if repeat == .one && !manual {
		return index
	}
	if index + 1 < count {
		return index + 1
	}
	return if repeat == .all || manual { 0 } else { -1 }
}

fn skip_music(mut a App, delta int) {
	if a.music.track.id == '' {
		return
	}
	stop_voice_playback(mut a)
	if (delta < 0 && ui.audio_position() > 3000) || a.music.queue.len < 2 {
		ui.audio_seek(0)
		if ui.audio_state() != .playing {
			resume_music(mut a)
		}
		sync_music(mut a)
		return
	}
	index := if delta < 0 {
		(a.music.index - 1 + a.music.queue.len) % a.music.queue.len
	} else {
		music_next_index(a.music.index, a.music.queue.len, a.music.repeat, true)
	}
	if !start_music_track(mut a, index) {
		stop_music(mut a)
	}
}

fn toggle_music(mut a App) {
	if a.music.track.id == '' {
		return
	}
	if a.music.playing {
		ui.audio_pause()
		sync_music(mut a)
	} else {
		stop_voice_playback(mut a)
		resume_music(mut a)
	}
}

fn resume_music(mut a App) {
	if ui.audio_state() == .stopped {
		if !start_music_track(mut a, a.music.index) {
			stop_music(mut a)
		}
		return
	}
	ui.audio_resume()
	sync_music(mut a)
}

// Playback events from ui: the system's media controls and the end of a
// track. They arrive on the main thread, also while Volt is in the
// background, so the next track starts right away.
fn on_music_event(event ui.AudioEvent) {
	mut a := app()
	if a.music.track.id == '' {
		return
	}
	match event.kind {
		.finished {
			index := music_next_index(a.music.index, a.music.queue.len, a.music.repeat, false)
			if index < 0 || !start_music_track(mut a, index) {
				stop_music(mut a)
			}
		}
		.next {
			skip_music(mut a, 1)
		}
		.previous {
			skip_music(mut a, -1)
		}
		.stopped, .failed {
			stop_music(mut a)
		}
		.resumed, .paused, .seeked, .none {
			sync_music(mut a)
		}
	}
	volt_refresh()
}

// Follows the player's state, which the system can also change, as when a
// call pauses it. Returns whether anything visible changed.
fn sync_music(mut a App) bool {
	state := ui.audio_state()
	if state == .stopped {
		stop_music(mut a)
		return true
	}
	mut changed := false
	playing := state == .playing
	if playing != a.music.playing {
		a.music.playing = playing
		changed = true
		if playing {
			start_music_presence(mut a)
			tick_music_later(mut a)
		} else {
			stop_music_presence(mut a)
		}
	}
	position := ui.audio_position()
	if position != a.music.position {
		a.music.position = position
		changed = true
	}
	return changed
}

fn tick_music(mut a App) {
	if a.music.timer != 0 {
		volt_cancel_timer(a.music.timer)
		a.music.timer = 0
	}
	tick_music_later(mut a)
}

// Moves the progress bar once a second while a track plays.
fn tick_music_later(mut a App) {
	if a.music.track.id == '' || !a.music.playing || a.music.timer != 0 {
		return
	}
	a.music.timer = volt_after(1, fn () {
		mut a := app()
		a.music.timer = 0
		if a.music.track.id == '' {
			return
		}
		if sync_music(mut a) {
			volt_refresh()
		}
		tick_music_later(mut a)
	})
}

fn seek_music(mut a App, delta int) {
	if a.music.track.id != '' {
		a.music.position = math.min(math.max(a.music.position + delta, 0), a.music.track.duration_ms)
		ui.audio_seek(a.music.position)
	}
}
