module main

import ui2

fn call_buttons(call VoiceCall) []ui2.Element {
	return voice_call_view(call, '', ui2.rect(0, 0, 400, 800), 24, 16).children.filter(it.kind == .button)
}

fn test_voice_call_layout_places_the_webview_above_the_call_panel() {
	b := ui2.rect(0, 0, 400, 800)
	voice := voice_call_layout(VoiceCall{ phase: .connected, video: 'off' }, b, 24, 16)
	assert voice.panel == ui2.rect(20, 297, 360, 206)
	assert voice_video_frame(voice) == ''

	unavailable := voice_call_layout(VoiceCall{ phase: .connected, video: 'unavailable' }, b, 24, 16)
	assert unavailable.panel.height == 150

	for video in ['local', 'remote'] {
		layout := voice_call_layout(VoiceCall{ phase: .connected, video: video }, b, 24, 16)
		assert layout.panel == ui2.rect(20, 562, 360, 206)
		assert layout.video == ui2.rect(0, 24, 400, 522)
		assert voice_video_frame(layout) == '0.0,24.0,400.0,522.0'
	}
	noticed := voice_call_layout(VoiceCall{
		phase:  .connected
		video:  'remote'
		notice: voice_video_in_use
	}, b, 24, 16)
	assert noticed.panel.height == 242
	assert noticed.video.y + noticed.video.height + 16 == noticed.panel.y
	// Video ends with the call.
	assert voice_video_frame(voice_call_layout(VoiceCall{ video: 'remote' }, b, 24, 16)) == ''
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
	assert local.len == 1 && local[0].text == 'Stop video'
	remote := call_buttons(VoiceCall{ phase: .connected, video: 'remote' }).filter(it.id == 'call_camera')
	assert remote.len == 1 && remote[0].text == 'Start video'
	assert remote[0].accessibility_label == 'Start video. Only one person can share video at a time'

	view := voice_call_view(VoiceCall{ phase: .connected, video: 'remote' }, '', ui2.rect(0, 0,
		400, 800), 24, 16)
	assert view.box.bg == 0
}

fn test_voice_call_blocks_a_second_camera() {
	mut a := app()
	saved := a.call
	defer {
		volt_cancel_timer(a.call.notice_timer)
		a.call = saved
	}
	a.call = VoiceCall{
		phase: .connected
		video: 'remote'
	}
	voice_action(mut a, 'call_camera')
	assert a.call.notice == voice_video_in_use
	assert a.call.video == 'remote'
}

fn test_video_call_text_is_translated() {
	for text in ['Start video', 'Stop video', voice_video_in_use, 'Camera permission is required',
		'Could not open the camera', 'The other person needs to update Volt to use video'] {
		assert text in russian_text
		assert text in japanese_text
	}
}
