// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import ui

fn C.volt_ios_circle(html &char, cb fn ()) int

fn (f FileInfo) is_circle_message() bool {
	return !f.blurred && f.is_circle && f.is_video_message() && f.duration_ms in 1 .. 60001
		&& f.size > 0 && f.size <= max_video_bytes
}

fn (f FileInfo) inline_circle() bool {
	$if android || ios {
		return f.is_circle_message()
	}
	return false
}

fn circle_manifest(bytes []u8, duration int, ephemeral bool) ?FileManifest {
	if !is_mp4(bytes) || bytes.len > max_video_bytes || duration < 1 || duration > 60000 {
		return none
	}
	return FileManifest{
		name:        'video-message.mp4'
		size:        bytes.len
		mime:        video_mime
		is_video:    true
		is_circle:   true
		width:       480
		height:      480
		duration_ms: duration
		ephemeral:   ephemeral
	}
}

fn start_circle(mut a App, camera string) {
	if a.screen != .chat || !thread_can_send(a) || a.chat.id <= 0 || a.chat.bot_id != 0
		|| a.call.phase != .idle || a.voice_draft.id != 0 || a.photo_pick.request != 0
		|| a.pending_image.bytes.len > 0 {
		return
	}
	stop_music(mut a)
	stop_voice_playback(mut a)
	volt_dismiss_keyboard()
	if camera !in ['rear', 'front'] {
		a.choosing_camera = true
		return
	}
	page := $embed_file('circle.html').to_string()
		.replace('>CANCEL<', '>' + tr('Cancel').to_upper() + '<')
		.replace('start(false, true, true)', 'start(${camera == 'front'}, ${a.circle_settings.zoom}, ${a.circle_settings.static_zoom})')
	request := $if android {
		C.volt_android_pick_photo(0, &char(page.str), false, true)
	} $else $if ios {
		C.volt_ios_circle(&char(page.str), fn () { volt_refresh() })
	} $else {
		0
	}
	if request == 0 {
		a.status = 'Could not open the camera'
		return
	}
	a.status = ''
	a.photo_pick = PhotoPick{
		request:     request
		chat_id:     a.chat.id
		thread_id:   a.chat.thread_id
		session_gen: a.session_gen
		circle:      true
	}
}

fn circle_message(mut a App, m MsgItem, frame ui.Rect) ui.Element {
	state := image_state(mut a, m.chat_id, m.file)
	if state.status != .ready {
		return video_attachment_button(mut a, m, frame)
	}
	if m.file.ephemeral && !state.acked {
		ack_local_media(mut a, m.chat_id, m.file.id, videos_dir(a.user_id))
	}
	return ui.view('circle:${m.id}', frame, ui.BoxStyle{ transparent: true }, [
		ui.image('round:${m.file.id}', 'circle:' + state.path, ui.rect(0, 0, frame.width, frame.height)),
		ui.view('', ui.rect(0, frame.height - 22, 48, 22), box(0x202832, 11), [
			label(voice_duration_label(m.file.duration_ms), ui.rect(0, 0, 48, 22), centered(0xffffff, 12, true)),
		]),
	])
}
