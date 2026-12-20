// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

// Taking photos and videos with the device camera.

// camera_available reports whether the open chat can start a capture now.
fn camera_available(a &App) bool {
	return a.chat.id > 0 && a.chat.bot_id == 0 && a.call.phase == .idle
}

fn start_camera(mut a App, video bool) {
	if a.screen != .chat || !thread_can_send(a) || !camera_available(a)
		|| a.photo_pick.request != 0 || a.pending_image.bytes.len > 0 {
		return
	}
	volt_dismiss_keyboard()
	request := platform_start_camera(video)
	if request == 0 {
		a.status = 'Could not open the camera'
		return
	}
	a.status = ''
	a.photo_pick = PhotoPick{
		request:     request
		chat_id:     a.chat.id
		session_gen: a.session_gen
	}
}
