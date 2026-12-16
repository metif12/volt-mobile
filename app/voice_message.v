// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import encoding.binary
import os
import rand
import ui

$if ios {
	#include "@DIR/voice_message_ios.h"
}

fn C.volt_android_voice_message(id int, action &char, path &char) int
fn C.volt_ios_voice_message(id int, action &char, path &char) int

const voice_mime = 'audio/wav'
const voice_max_bytes = 4 * 1024 * 1024
const voice_min_ms = 250
const voice_max_ms = 120000

enum VoiceDraftPhase {
	idle
	opening
	recording
	stopping
	ready
	sending
}

struct VoiceDraft {
	id   int
	path string
mut:
	phase       VoiceDraftPhase
	send_on_stop bool
	manifest    FileManifest
	client_id   string
	reply_to_id int
	problem     string
}

struct VoicePlayback {
	id         int
	file_id    int
	message_id int
mut:
	path    string // Owned by playback for received messages; drafts own their file.
	playing bool
}

fn (f FileInfo) is_voice_message() bool {
	return f.id > 0 && f.is_voice && f.mime == voice_mime && !f.ephemeral && !f.chunked
		&& f.size > 44 && f.size <= voice_max_bytes && f.duration_ms >= voice_min_ms
		&& f.duration_ms <= voice_max_ms
}

fn voice_message_duration(wav []u8) int {
	if wav.len < 44 || wav.len > voice_max_bytes || wav[..4].bytestr() != 'RIFF'
		|| wav[8..12].bytestr() != 'WAVE' {
		return 0
	}
	mut offset := 12
	mut pcm := false
	for offset <= wav.len - 8 {
		kind := wav[offset..offset + 4].bytestr()
		size := binary.little_endian_u32(wav[offset + 4..offset + 8])
		data_offset := offset + 8
		if size > u32(wav.len - data_offset) {
			return 0
		}
		chunk_end := data_offset + int(size)
		if kind == 'fmt ' && size >= 16 {
			pcm = binary.little_endian_u16(wav[data_offset..]) == 1
				&& binary.little_endian_u16(wav[data_offset + 2..]) == 1
				&& binary.little_endian_u32(wav[data_offset + 4..]) == 16000
				&& binary.little_endian_u16(wav[data_offset + 14..]) == 16
		} else if kind == 'data' && pcm && size % 2 == 0 {
			return int(size / 32)
		}
		offset = chunk_end + int(size % 2)
	}
	return 0
}

fn voice_media_available() bool {
	$if android || ios {
		return true
	} $else {
		return false
	}
}

fn voice_media(id int, action string, path string) int {
	$if android {
		return C.volt_android_voice_message(id, &char(action.str), &char(path.str))
	} $else $if ios {
		return C.volt_ios_voice_message(id, &char(action.str), &char(path.str))
	} $else {
		return 0
	}
}

fn voice_temp_dir() string {
	return os.join_path(platform_data_dir(), 'voice-temp')
}

fn new_voice_path() string {
	return os.join_path(voice_temp_dir(), rand.uuid_v4() + '.wav')
}

fn start_voice_draft(mut a App) {
	if a.screen != .chat || a.chat.id <= 0 || a.call.phase != .idle || a.voice_draft.id != 0
		|| !voice_media_available() {
		return
	}
	os.mkdir_all(voice_temp_dir()) or {
		a.status = 'Could not open the voice recorder'
		return
	}
	stop_music(mut a)
	stop_voice_playback(mut a)
	volt_dismiss_keyboard()
	a.status = ''
	a.voice_next_id++
	a.voice_draft = VoiceDraft{
		id:    a.voice_next_id
		path:  new_voice_path()
		phase: .opening
	}
	voice_media(a.voice_draft.id, 'start', a.voice_draft.path)
	schedule_voice_poll(mut a)
}

fn release_voice_draft(mut a App) {
	if a.voice_draft.phase == .opening {
		// Don't start recording after the user has let go during a permission prompt.
		clear_voice_draft(mut a)
	} else if a.voice_draft.phase == .recording {
		a.voice_draft.send_on_stop = true
		stop_voice_draft(mut a)
	}
}

fn stop_voice_draft(mut a App) {
	if a.voice_draft.phase == .recording {
		a.voice_draft.phase = .stopping
		voice_media(a.voice_draft.id, 'finish', '')
	}
}

fn clear_voice_draft(mut a App) {
	draft := a.voice_draft
	if draft.id == 0 {
		return
	}
	if a.voice_playback.id != 0 && a.voice_playback.file_id == 0 {
		stop_voice_playback(mut a)
	}
	voice_media(draft.id, 'cancel', '')
	if draft.phase != .sending {
		os.rm(draft.path) or {}
	}
	a.voice_draft = VoiceDraft{}
}

fn finish_voice_draft(mut a App) {
	draft := a.voice_draft
	voice_media(draft.id, 'take', '')
	size := os.file_size(draft.path)
	if size <= 44 || size > voice_max_bytes {
		clear_voice_draft(mut a)
		a.status = 'Could not record voice message'
		return
	}
	mut bytes := os.read_bytes(draft.path) or { []u8{} }
	duration := voice_message_duration(bytes)
	unsafe { bytes.free() }
	if duration < voice_min_ms || duration > voice_max_ms {
		clear_voice_draft(mut a)
		a.status = 'Recording is too short or could not be read'
		return
	}
	a.voice_draft.manifest = FileManifest{
		name:        'voice-message.wav'
		size:        int(size)
		mime:        voice_mime
		is_voice:    true
		duration_ms: duration
	}
	a.voice_draft.phase = .ready
	if draft.send_on_stop {
		send_voice_draft(mut a)
	}
}

fn schedule_voice_poll(mut a App) {
	if a.voice_polling {
		return
	}
	a.voice_polling = true
	volt_after(0.2, fn () {
		mut a := app()
		a.voice_polling = false
		if poll_voice_audio(mut a) {
			volt_refresh()
		}
	})
}

fn poll_voice_audio(mut a App) bool {
	phase := a.voice_draft.phase
	playing := a.voice_playback.playing
	if a.voice_draft.phase in [.opening, .recording, .stopping] {
		result := voice_media(a.voice_draft.id, 'status', '')
		match result {
			1 {}
			2 {
				if a.voice_draft.phase == .opening {
					a.voice_draft.phase = .recording
				}
			}
			3 {
				finish_voice_draft(mut a)
			}
			else {
				clear_voice_draft(mut a)
				a.status = match result {
					0 { '' }
					-2 { 'Microphone permission is required to record' }
					-3 { 'Recording is too short' }
					else { 'Could not record voice message' }
				}
			}
		}
	}
	if a.voice_playback.playing && voice_media(0, 'playing', '') == 0 {
		stop_voice_playback(mut a)
	}
	if a.voice_draft.phase in [.opening, .recording, .stopping] || a.voice_playback.playing {
		schedule_voice_poll(mut a)
	}
	return a.voice_draft.phase != phase || a.voice_playback.playing != playing
}

fn stop_voice_playback(mut a App) {
	if a.voice_playback.id == 0 {
		return
	}
	voice_media(0, 'stop_playing', '')
	if a.voice_playback.path != '' {
		os.rm(a.voice_playback.path) or {}
	}
	a.voice_playback = VoicePlayback{}
}

fn preview_voice_draft(mut a App) {
	if a.voice_draft.phase != .ready || a.call.phase != .idle {
		return
	}
	playing := a.voice_playback.playing
	stop_voice_playback(mut a)
	if playing {
		return
	}
	a.voice_draft.problem = ''
	if voice_media(0, 'play', a.voice_draft.path) == 0 {
		a.voice_draft.problem = 'Could not play recording'
		return
	}
	a.voice_next_id++
	a.voice_playback = VoicePlayback{
		id:      a.voice_next_id
		playing: true
	}
	schedule_voice_poll(mut a)
}

fn play_voice_message(mut a App, message_id int) {
	if a.screen != .chat || a.call.phase != .idle || !voice_media_available() {
		return
	}
	index := message_index(a.msgs, message_id)
	if index >= a.msgs.len || a.msgs[index].id != message_id {
		return
	}
	msg := a.msgs[index]
	if !msg.file.is_voice_message() {
		return
	}
	stop_music(mut a)
	toggle_off := a.voice_playback.file_id == msg.file.id
	stop_voice_playback(mut a)
	if toggle_off {
		return
	}
	a.status = ''
	a.voice_next_id++
	request := a.voice_next_id
	a.voice_playback = VoicePlayback{
		id:         request
		file_id:    msg.file.id
		message_id: msg.id
	}
	c := a.crypto()
	gen := a.session_gen
	saved_chat := a.chat.is_saved
	spawn fn [c, msg, request, gen, saved_chat] () {
		mut cr := c
		path := new_voice_path()
		saved := cr.download_voice_message(gen, msg.chat_id, msg.file, path, !saved_chat)
		problem := if saved { '' } else { 'Could not load voice message. Tap to retry.' }
		post(-1, fn [request, path, problem] (mut a App) {
			if a.voice_playback.id != request || problem != '' || !platform_foreground() {
				os.rm(path) or {}
				if a.voice_playback.id == request {
					stop_voice_playback(mut a)
					a.status = problem
				}
				return
			}
			a.voice_playback.path = path
			if voice_media(0, 'play', path) == 0 {
				stop_voice_playback(mut a)
				a.status = 'Could not play voice message'
				return
			}
			a.voice_playback.playing = true
			schedule_voice_poll(mut a)
		})
	}()
}

// download_voice_message copies the voice message to path for playback. It
// prefers this device's copy, then the server, then another participant's
// device once the server erased it.
fn (mut c Crypto) download_voice_message(gen int, chat_id int, file FileInfo, path string, recoverable bool) bool {
	local := local_voice_path(c.user_id, chat_id, file.id)
	if mut cached := os.read_bytes(local) {
		defer {
			unsafe { cached.free() }
		}
		if valid_voice_copy(cached, file) {
			write_private_file(path, cached) or { return false }
			return true
		}
	}
	mut envelope := c.api.download_file(chat_id, file.id) or {
		if err.code() != 410 || !recoverable {
			return false
		}
		c.receive_file_recovery(gen, chat_id, file.id, 2 * 60 * 1000) or { return false }
	}
	defer {
		unsafe { envelope.free() }
	}
	mut bytes := c.decode_chat_file(chat_id, envelope) or { return false }
	defer {
		unsafe { bytes.free() }
	}
	if !valid_voice_copy(bytes, file) {
		return false
	}
	write_private_file(local, bytes) or {}
	write_private_file(path, bytes) or { return false }
	return true
}

fn valid_voice_copy(bytes []u8, file FileInfo) bool {
	return bytes.len == file.size && voice_message_duration(bytes) == file.duration_ms
}

// Private conversations erase voice messages once the other participants
// downloaded them. Saved Messages keep theirs: no other participant can
// supply a copy to this account's other devices.
fn voice_upload_ephemeral(chat ChatItem) bool {
	return chat.private && !chat.is_saved
}

fn send_voice_draft(mut a App) {
	if a.voice_draft.phase != .ready || a.screen != .chat {
		return
	}
	stop_voice_playback(mut a)
	if a.voice_draft.client_id == '' {
		a.voice_draft.client_id = rand.uuid_v4()
		a.voice_draft.reply_to_id = a.reply_to_id
		a.reply_to_id = 0
	}
	a.voice_draft.phase = .sending
	a.voice_draft.problem = ''
	draft := a.voice_draft
	c := a.crypto()
	chat := a.chat
	gen := a.session_gen
	spawn fn [draft, c, chat, gen] () {
		mut cr := c
		mut manifest := draft.manifest
		message := cr.publish_voice_message(chat, draft, mut manifest) or { MsgItem{} }
		post(-1, fn [draft, gen, manifest, message] (mut a App) {
			if a.voice_draft.id != draft.id || message.id > 0 {
				os.rm(draft.path) or {}
			}
			if a.voice_draft.id == draft.id {
				if message.id > 0 {
					a.voice_draft = VoiceDraft{}
				} else {
					a.voice_draft.manifest = manifest
					a.voice_draft.phase = .ready
					a.voice_draft.problem = 'Could not send voice message'
				}
			}
			if a.session_gen == gen && message.id > 0 {
				add_live_message(mut a, message)
			}
		})
	}()
}

fn (mut c Crypto) publish_voice_message(chat ChatItem, draft VoiceDraft, mut manifest FileManifest) !MsgItem {
	if manifest.id == 0 {
		mut bytes := os.read_bytes(draft.path)!
		defer {
			unsafe { bytes.free() }
		}
		ephemeral := voice_upload_ephemeral(chat)
		id := c.upload_chat_file(chat, bytes, ephemeral, .attachment)!
		// The uploader counts as having a copy, so keep one before posting.
		write_private_file(local_voice_path(c.user_id, chat.id, id), bytes) or {
			if ephemeral {
				return error('could not keep a local copy: ${err.msg()}')
			}
		}
		manifest = FileManifest{ ...manifest, id: id }
	}
	return c.send_with_bridge_text(chat, file_message_text(manifest), '[Voice message]',
		draft.client_id, draft.reply_to_id)
}

fn voice_duration_label(duration_ms int) string {
	seconds := (duration_ms + 999) / 1000
	return '${seconds / 60}:${(seconds % 60):02d}'
}

fn voice_message_button(a &App, msg MsgItem, frame ui.Rect) ui.Element {
	duration := voice_duration_label(msg.file.duration_ms)
	if !voice_media_available() {
		return label(tr('Voice message · {duration}').replace('{duration}', duration), frame,
			style(theme().dim, 13, false))
	}
	text, action := if a.voice_playback.file_id != msg.file.id {
		'▶  ${duration}', tr('Play voice message · {duration}').replace('{duration}', duration)
	} else if a.voice_playback.playing {
		'■  ' + tr('Stop'), tr('Stop voice message')
	} else {
		tr('Loading…'), tr('Cancel loading voice message')
	}
	control_w := (frame.width - 6) / 2
	return ui.view('voice_message:${msg.id}', frame, ui.BoxStyle{ transparent: true }, [
		ui.Element{
			...ui.button('play_voice:${msg.id}', text, ui.rect(0, 0, control_w, frame.height),
				box(theme().panel, 8), centered(theme().text, 13, true))
			accessibility_label: action
		},
		ui.button('transcribe_voice:${msg.id}', tr('Transcribe'), ui.rect(control_w + 6, 0, control_w,
			frame.height), box(theme().panel, 8), centered(theme().text, 13, true)),
	])
}

fn voice_draft_view(a &App, b ui.Rect) ui.Element {
	width := if b.width < 304 { b.width - 24 } else { 280.0 }
	button_w := width - 24
	height := 220.0
	draft := a.voice_draft
	title := match draft.phase {
		.opening { tr('Opening microphone…') }
		.recording, .stopping { tr('Recording voice message…') }
		.sending { tr('Sending voice message…') }
		else {
			if draft.problem != '' {
				error_text(draft.problem)
			} else {
				tr('Voice message · {duration}').replace('{duration}', voice_duration_label(draft.manifest.duration_ms))
			}
		}
	}
	mut content := [
		label(title, ui.rect(12, 6, button_w, 42), ui.TextStyle{
			color:  theme().text
			size:   15
			bold:   true
			align:  .center
			valign: .middle
			lines:  2
		}),
	]
	if draft.phase == .recording {
		content << ui.button('voice_stop', tr('Stop recording'), ui.rect(12, 100, button_w, 44),
			box(theme().outgoing, 9), centered(theme().accent, 15, true))
	}
	if draft.phase == .ready {
		content << ui.button('voice_preview', if a.voice_playback.playing {
			tr('Stop preview')
		} else {
			tr('Play preview')
		}, ui.rect(12, 50, button_w, 44), box(theme().input, 9), centered(theme().text, 15, true))
		content << ui.button('voice_send', if draft.client_id != '' {
			tr('Retry send')
		} else {
			tr('Send voice message')
		},
			ui.rect(12, 100, button_w, 44), box(theme().outgoing, 9), centered(theme().accent, 15, true))
	}
	if draft.phase != .sending {
		content << ui.button('voice_discard', tr('Discard'), ui.rect(12, 150, button_w, 44),
			box(theme().input, 9), centered(theme().dim, 15, false))
	}
	return ui.view('voice_message_dialog', b, ui.BoxStyle{ transparent: true }, [
		ui.Element{
			...ui.button('voice_message_backdrop', '', b, ui.BoxStyle{ transparent: true },
				ui.TextStyle{})
			accessibility_role: 'presentation'
		},
		ui.view('voice_message_options', ui.rect((b.width - width) / 2, (b.height - height) / 2,
			width, height), box(theme().panel, 12), content),
	])
}
