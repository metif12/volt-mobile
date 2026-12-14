module main

import os
import ui

fn test_camera_preferences_default_to_ask_and_survive_restart() {
	dir := os.join_path(os.temp_dir(), 'volt-camera-${os.getpid()}')
	defer {
		os.rmdir_all(dir) or {}
	}
	defaults := load_circle_settings(dir)
	assert defaults.camera == 'ask'
	assert defaults.zoom && defaults.static_zoom
	for camera in ['front', 'rear', 'ask'] {
		prefs := CircleSettings{ camera: camera, zoom: camera != 'rear', static_zoom: false }
		save_circle_settings(dir, prefs) or { panic(err) }
		assert load_circle_settings(dir) == prefs
	}
	os.write_file(os.join_path(dir, 'video-message-settings'), 'front,true') or { panic(err) }
	assert load_circle_settings(dir) == defaults
}

fn test_camera_settings_present_all_choices_and_disable_hidden_zoom() {
	mut a := app()
	previous := a.circle_settings
	defer { a.circle_settings = previous }
	a.circle_settings = CircleSettings{ zoom: false }
	view := circle_settings_view(a, ui.rect(0, 0, 300, 0))
	assert view.children.filter(it.id.starts_with('camera:')).map(it.id) == [
		'camera:ask',
		'camera:rear',
		'camera:front',
	]
	assert !view.children.last().children.last().enabled
}

fn test_taps_only_toggle_and_ask_needs_explicit_camera_choice() {
	mut a := app()
	screen, chat, mode, prefs := a.screen, a.chat, a.video_mode, a.circle_settings
	defer {
		a.screen = screen
		a.chat = chat
		a.video_mode = mode
		a.circle_settings = prefs
		a.choosing_camera = false
	}
	a.screen = .chat
	a.chat = ChatItem{ id: 48, is_dm: true }
	a.video_mode = false
	a.circle_settings = CircleSettings{}
	on_event('record_message')
	assert a.video_mode
	assert !a.choosing_camera && a.photo_pick.request == 0 && a.voice_draft.id == 0
	on_event('record_hold')
	assert a.choosing_camera && a.photo_pick.request == 0
	on_event('record_release')
	assert a.choosing_camera && a.photo_pick.request == 0
	on_event('cancel_camera')
	assert !a.choosing_camera
	on_event('record_message')
	assert !a.video_mode && a.voice_draft.id == 0 && a.photo_pick.request == 0
}
