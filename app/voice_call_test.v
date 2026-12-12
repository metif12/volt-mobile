// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import ui

fn call_buttons(call VoiceCall) []ui.Element {
	return voice_call_view(call, '', ui.rect(0, 0, 400, 800), 24, 16).children.filter(it.kind == .button || it.button_behavior)
}

fn test_voice_call_layout_places_the_webview_above_the_call_panel() {
	b := ui.rect(0, 0, 400, 800)
	voice := voice_call_layout(VoiceCall{ phase: .connected, video: 'off' }, b, 24, 16)
	assert voice.panel == ui.rect(20, 273, 360, 254)
	assert voice_video_frame(voice) == ''

	unavailable := voice_call_layout(VoiceCall{ phase: .connected, video: 'unavailable' }, b, 24, 16)
	assert unavailable.panel.height == 254

	for video in ['local', 'remote', 'both'] {
		layout := voice_call_layout(VoiceCall{ phase: .connected, video: video }, b, 24, 16)
		assert layout.panel == ui.rect(20, 656, 360, 112)
		assert layout.video == ui.rect(0, 24, 400, 616)
		assert voice_video_frame(layout) == '0.0,24.0,400.0,616.0'
	}
	noticed := voice_call_layout(VoiceCall{
		phase:  .connected
		video:  'both'
		notice: 'Camera permission is required'
	}, b, 24, 16)
	assert noticed.panel.height == 148
	assert noticed.video.y + noticed.video.height + 16 == noticed.panel.y
	// Video ends with the call.
	assert voice_video_frame(voice_call_layout(VoiceCall{ video: 'remote' }, b, 24, 16)) == ''
}

fn test_voice_call_can_return_to_chat_and_restore_the_same_video_call() {
	mut a := app()
	saved := a.call
	defer {
		a.call = saved
	}
	a.call = VoiceCall{
		id:         'active-call'
		chat_id:    42
		generation: 7
		phase:      .connected
		video:      'both'
		muted:      true
	}
	b := ui.rect(0, 0, 400, 800)
	expanded := voice_video_frame(voice_call_layout(a.call, b, 24, 16))
	assert expanded != ''
	assert call_buttons(a.call).any(it.id == 'call_minimize')
	on_event('back')
	assert a.call.minimized
	assert !a.call.is_modal('')
	assert a.call.shows_video()
	assert voice_video_frame(voice_call_layout(a.call, b, 24, 16)) == ''
	on_event('call_restore')
	assert a.call.is_modal('')
	assert !a.call.minimized
	assert a.call.phase == .connected
	assert a.call.id == 'active-call'
	assert a.call.chat_id == 42
	assert a.call.generation == 7
	assert a.call.muted
	assert voice_video_frame(voice_call_layout(a.call, b, 24, 16)) == expanded

	a.call = VoiceCall{ phase: .incoming }
	assert !call_buttons(a.call).any(it.id == 'call_minimize')
	voice_action(mut a, 'back')
	assert !a.call.minimized
}

fn test_voice_call_camera_button_follows_the_video_state() {
	mut a := app()
	a.active_language = .english
	assert !call_buttons(VoiceCall{ phase: .incoming, video: 'off' }).any(it.id == 'call_camera')
	assert !call_buttons(VoiceCall{ phase: .connected, video: 'unavailable' }).any(it.id == 'call_camera')
	assert !call_buttons(VoiceCall{ phase: .answering, video: 'off' }).any(it.id == 'call_camera')

	off := call_buttons(VoiceCall{ phase: .connected, video: 'off' }).filter(it.id == 'call_camera')
	assert off.len == 1 && off[0].text == 'Start video' && off[0].accessibility_label == ''
	local := call_buttons(VoiceCall{ phase: .connected, video: 'local' }).filter(it.id == 'call_camera')
	assert local.len == 1 && local[0].text == '' && local[0].accessibility_label == 'Stop video'
	remote := call_buttons(VoiceCall{ phase: .connected, video: 'remote' }).filter(it.id == 'call_camera')
	assert remote.len == 1 && remote[0].text == '' && remote[0].accessibility_label == 'Start video'
	both := call_buttons(VoiceCall{ phase: .connected, video: 'both' }).filter(it.id == 'call_camera')
	assert both.len == 1 && both[0].text == '' && both[0].accessibility_label == 'Stop video'

	view := voice_call_view(VoiceCall{ phase: .connected, video: 'remote' }, '', ui.rect(0, 0,
		400, 800), 24, 16)
	assert view.box.bg == 0
}

fn test_video_call_controls_fit_in_a_single_row_on_a_narrow_screen() {
	b := ui.rect(0, 0, 320, 640)
	call := VoiceCall{ phase: .connected, video: 'both', muted: true, camera_pending: true }
	panel := voice_call_layout(call, b, 24, 16).panel
	buttons := voice_call_view(call, '', b, 24, 16).children.filter(it.button_behavior)
	assert buttons.map(it.id) == ['call_mute', 'call_camera', 'call_speaker', 'call_minimize',
		'call_hangup']
	assert !buttons[1].enabled
	for i, button in buttons {
		assert button.frame == ui.rect(34 + i * 52, panel.y + 56, 44, 44)
		assert button.text == '' && button.accessibility_label != ''
		assert button.children.len == 1 && button.children[0].kind == .image
	}
	assert call_buttons(VoiceCall{ phase: .outgoing, video: 'local' }).map(it.id) == [
		'call_camera',
		'call_minimize',
		'call_hangup',
	]
}

fn test_voice_call_options_and_independent_camera() {
	mut a := app()
	saved := a.call
	defer {
		a.call = saved
	}
	options := call_buttons(VoiceCall{ phase: .choosing })
	assert options.map(it.id) == ['call_start_voice', 'call_start_video', 'call_cancel']
	a.call = VoiceCall{ phase: .choosing }
	voice_action(mut a, 'call_cancel')
	assert a.call.phase == .idle

	a.call = VoiceCall{
		phase:      .connected
		generation: 1
		video:      'remote'
	}
	voice_action(mut a, 'call_camera')
	assert a.call.camera_pending
	handle_voice_media_event(mut a, VoiceMediaEvent{ generation: 1, kind: 'video', value: 'both' })
	handle_voice_media_event(mut a, VoiceMediaEvent{ generation: 1, kind: 'camera_done' })
	assert a.call.local_camera_on()
	assert !a.call.camera_pending
	voice_action(mut a, 'call_camera')
	assert a.call.camera_pending
	handle_voice_media_event(mut a, VoiceMediaEvent{ generation: 1, kind: 'video', value: 'remote' })
	handle_voice_media_event(mut a, VoiceMediaEvent{ generation: 1, kind: 'camera_done' })
	assert !a.call.local_camera_on()
	assert a.call.shows_video()
}

fn test_voice_call_speaker_choice_survives_video_changes() {
	mut a := app()
	saved := a.call
	saved_language := a.active_language
	defer {
		a.call = saved
		a.active_language = saved_language
	}
	a.active_language = .english
	assert !call_buttons(VoiceCall{ phase: .incoming }).any(it.id == 'call_speaker')
	a.call = VoiceCall{
		phase:      .connecting
		generation: 2
	}
	handle_voice_media_event(mut a, VoiceMediaEvent{ generation: 2, kind: 'connected' })
	handle_voice_media_event(mut a, VoiceMediaEvent{ generation: 2, kind: 'speaker_done', value: 'false' })
	assert !a.call.speaker_on
	assert call_buttons(a.call).filter(it.id == 'call_speaker')[0].accessibility_label == 'Turn speaker on'
	handle_voice_media_event(mut a, VoiceMediaEvent{ generation: 2, kind: 'video', value: 'remote' })
	assert a.call.speaker_pending && a.call.speaker_request
	handle_voice_media_event(mut a, VoiceMediaEvent{ generation: 2, kind: 'speaker_done', value: 'true' })
	assert a.call.speaker_on
	assert call_buttons(a.call).filter(it.id == 'call_speaker')[0].accessibility_label == 'Turn speaker off'
	voice_action(mut a, 'call_speaker')
	assert a.call.speaker_pending && !a.call.speaker_request
	handle_voice_media_event(mut a, VoiceMediaEvent{ generation: 2, kind: 'speaker_done', value: 'false' })
	handle_voice_media_event(mut a, VoiceMediaEvent{ generation: 2, kind: 'video', value: 'off' })
	handle_voice_media_event(mut a, VoiceMediaEvent{ generation: 2, kind: 'video', value: 'local' })
	assert !a.call.speaker_pending
	assert !a.call.speaker_on
	voice_action(mut a, 'call_speaker')
	handle_voice_media_event(mut a, VoiceMediaEvent{ generation: 2, kind: 'speaker_done', value: 'true' })
	handle_voice_media_event(mut a, VoiceMediaEvent{ generation: 2, kind: 'video', value: 'off' })
	assert !a.call.speaker_pending
	assert a.call.speaker_on
}

fn test_video_call_text_is_translated() {
	for text in ['Start video call', 'Start video', 'Stop video', 'Camera permission is required',
		'Could not open the camera', 'The other person needs to update Volt to use video'] {
		assert text in russian_text
		assert text in japanese_text
	}
}
