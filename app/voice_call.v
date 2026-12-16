// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import rand
import time
import ui
import x.json2

const voice_ring_seconds = 45

struct VoiceSignal {
	call_type     string
	call_id       string
	chat_id       int
	from_username string
	description   string
	expires_at    i64
}

fn parse_voice_signal(frame string) ?VoiceSignal {
	if !frame.contains('"call_type"') {
		return none
	}
	signal := json2.decode[VoiceSignal](frame) or { return none }
	if signal.call_id == '' || signal.chat_id <= 0 {
		return none
	}
	return signal
}

enum VoicePhase {
	idle
	choosing
	preparing
	outgoing
	incoming
	answering
	connecting
	connected
}

struct VoiceCall {
	id         string
	chat_id    int
	name       string
	generation int
	offer      string
mut:
	phase      VoicePhase
	minimized  bool
	muted      bool
	deadline   ui.TimerId
	publishing bool
	delivery   chan bool
	// The WebView reports `unavailable`, `off`, `local`, `remote` or `both`.
	video           string
	video_frame     string
	camera_pending  bool
	speaker_choice  ?bool
	speaker_on      bool
	speaker_request bool
	speaker_pending bool
	notice          string
	notice_timer    ui.TimerId
}

const call_return_bar_h = 40.0

fn (call VoiceCall) can_minimize() bool {
	return call.phase in [.preparing, .outgoing, .answering, .connecting, .connected]
}

fn (call VoiceCall) is_modal(notice string) bool {
	return (call.phase != .idle && !call.minimized) || notice != ''
}

fn (call VoiceCall) local_camera_on() bool {
	return call.video in ['local', 'both']
}

fn (call VoiceCall) shows_video() bool {
	return call.phase != .idle && call.video in ['local', 'remote', 'both']
}

fn (call VoiceCall) can_toggle_camera() bool {
	return call.phase in [.outgoing, .connecting, .connected]
		&& call.video in ['off', 'local', 'remote', 'both']
}

fn (call VoiceCall) wants_speaker() bool {
	return call.speaker_choice or { call.shows_video() }
}

fn update_call_speaker(mut call VoiceCall, force bool) {
	if call.phase != .connected || call.speaker_pending {
		return
	}
	enable := call.wants_speaker()
	if force || enable != call.speaker_on {
		call.speaker_request = enable
		call.speaker_pending = true
		platform_voice_command(call.generation, 'speaker', enable.str())
	}
}

fn start_voice_call(mut a App, camera bool) {
	if !a.chat.can_call || a.call.phase != .choosing {
		return
	}
	clear_voice_draft(mut a)
	stop_music(mut a)
	stop_voice_playback(mut a)
	a.call_generation++
	a.call = VoiceCall{
		id:         rand.uuid_v4()
		chat_id:    a.chat.id
		name:       a.chat.display_name()
		generation: a.call_generation
		phase:      .preparing
	}
	a.call_notice = ''
	volt_dismiss_keyboard()
	set_voice_deadline(mut a, 45, 'Could not open the microphone', '')
	start_voice_media(mut a, 'offer', '', camera)
}

fn receive_voice_signal(mut a App, signal VoiceSignal) {
	if signal.call_type == 'ring' {
		remaining := signal.expires_at - time.now().unix_milli()
		if remaining <= 0 || a.call.id == signal.call_id {
			return
		}
		if a.call.phase !in [.idle, .choosing] {
			platform_set_call_ring(signal.call_id, false)
			spawn send_voice_terminal(a.api, VoiceCall{
				id:      signal.call_id
				chat_id: signal.chat_id
			}, 'reject')
			return
		}
		if a.voice_draft.phase in [.opening, .recording, .stopping] {
			clear_voice_draft(mut a)
		}
		stop_music(mut a)
		stop_voice_playback(mut a)
		a.call_generation++
		a.call = VoiceCall{
			id:         signal.call_id
			chat_id:    signal.chat_id
			name:       signal.from_username
			generation: a.call_generation
			offer:      signal.description
			phase:      .incoming
		}
		a.call_notice = ''
		volt_dismiss_keyboard()
		set_voice_deadline(mut a, f64(remaining) / 1000, 'Missed call', '')
		platform_set_call_ring(signal.call_id, true)
		return
	}
	if a.call.id != signal.call_id || a.call.chat_id != signal.chat_id {
		return
	}
	match signal.call_type {
		'accept' {
			if a.call.phase == .outgoing {
				a.call.phase = .connecting
				set_voice_deadline(mut a, 25, 'Could not connect the call', 'hangup')
				platform_voice_command(a.call.generation, 'apply_answer', signal.description)
			}
		}
		'reject' {
			if a.call.phase == .outgoing {
				finish_voice_call(mut a, 'Call declined', '')
			}
		}
		'hangup' {
			finish_voice_call(mut a, 'Call ended', '')
		}
		else {}
	}
}

fn voice_action(mut a App, action string) {
	match action {
		'call_start_voice', 'call_start_video' {
			start_voice_call(mut a, action == 'call_start_video')
		}
		'call_cancel', 'back' {
			if a.call.phase == .choosing {
				a.call = VoiceCall{}
			} else if action == 'back' && a.call.can_minimize() {
				a.call.minimized = true
			}
		}
		'call_minimize' {
			if a.call.can_minimize() {
				a.call.minimized = true
			}
		}
		'call_restore' {
			if a.call.minimized {
				volt_dismiss_keyboard()
				a.call.minimized = false
			}
		}
		'call_accept' {
			if a.call.phase == .incoming {
				platform_set_call_ring(a.call.id, false)
				a.call.phase = .answering
				set_voice_deadline(mut a, 25, 'Could not connect the call', 'reject')
				start_voice_media(mut a, 'answer', a.call.offer, false)
			}
		}
		'call_reject' {
			if a.call.phase == .incoming {
				finish_voice_call(mut a, '', 'reject')
			}
		}
		'call_hangup' {
			finish_voice_call(mut a, '', voice_exit_signal(a.call.phase))
		}
		'call_mute' {
			if a.call.phase == .connected {
				a.call.muted = !a.call.muted
				platform_voice_command(a.call.generation, 'mute', a.call.muted.str())
			}
		}
		'call_camera' {
			if a.call.can_toggle_camera() && !a.call.camera_pending {
				a.call.camera_pending = true
				platform_voice_command(a.call.generation, 'camera', (!a.call.local_camera_on()).str())
			}
		}
		'call_speaker' {
			if a.call.phase == .connected && !a.call.speaker_pending {
				a.call.speaker_choice = !a.call.speaker_on
				update_call_speaker(mut a.call, false)
			}
		}
		'call_close' {
			a.call_notice = ''
		}
		else {}
	}
}

fn voice_exit_signal(phase VoicePhase) string {
	return match phase {
		.idle, .choosing, .preparing { '' }
		.incoming, .answering { 'reject' }
		else { 'hangup' }
	}
}

fn set_voice_deadline(mut a App, seconds f64, message string, signal string) {
	volt_cancel_timer(a.call.deadline)
	generation := a.call.generation
	a.call.deadline = volt_after(seconds, fn [generation, message, signal] () {
		mut current := app()
		if current.call.generation == generation {
			finish_voice_call(mut current, message, signal)
		}
	})
}

fn show_voice_notice(mut a App, message string) {
	if a.call.phase == .idle || message == '' {
		return
	}
	volt_cancel_timer(a.call.notice_timer)
	a.call.notice = message
	generation := a.call.generation
	a.call.notice_timer = volt_after(5, fn [generation] () {
		mut current := app()
		if current.call.generation == generation {
			current.call.notice = ''
		}
	})
}

fn finish_voice_call(mut a App, message string, signal string) {
	call := a.call
	if call.phase == .idle {
		return
	}
	volt_cancel_timer(call.deadline)
	volt_cancel_timer(call.notice_timer)
	if call.phase == .incoming {
		platform_set_call_ring(call.id, false)
	}
	platform_voice_command(call.generation, 'close', '')
	a.call = VoiceCall{}
	if call.minimized {
		if message != '' {
			a.status = message
		}
	} else {
		a.call_notice = message
	}
	if signal != '' {
		spawn send_voice_terminal(a.api, call, signal)
	}
}

struct VoiceCallRequest {
	call_type   string
	call_id     string
	description string
	connected   bool
}

fn (api Api) voice_signal(call VoiceCall, kind string, description string) ! {
	api.request('POST', '/chats/${call.chat_id}/call', json2.encode(VoiceCallRequest{
		call_type:   kind
		call_id:     call.id
		description: description
		connected:   call.phase == .connected
	}))!
}

fn send_voice_terminal(api Api, call VoiceCall, signal string) {
	if call.publishing {
		// Preserve order if the user hangs up while the offer or answer is in flight.
		_ := <-call.delivery
	}
	api.voice_signal(call, signal, '') or {}
}

fn publish_voice_signal(mut a App, kind string, description string) {
	previous := a.call
	a.call.publishing = true
	a.call.delivery = chan bool{cap: 1}
	call := a.call
	api := a.api
	gen := a.session_gen
	spawn fn [gen, api, previous, call, kind, description] () {
		if previous.publishing {
			_ := <-previous.delivery
		}
		mut failure := ''
		api.voice_signal(call, kind, description) or { failure = err.msg() }
		call.delivery <- true
		if failure != '' && kind != 'connected' {
			post(gen, fn [call, failure] (mut a App) {
				if a.call.id == call.id {
					finish_voice_call(mut a, failure, voice_exit_signal(a.call.phase))
				}
			})
		}
	}()
}

fn voice_media_events(mut a App) {
	for {
		event := platform_take_voice_event() or { break }
		if event.kind.starts_with('transcript_') {
			voice_transcript_event(mut a, event.generation, event.kind, event.value)
		} else {
			handle_voice_media_event(mut a, event)
		}
	}
}

fn handle_voice_media_event(mut a App, event VoiceMediaEvent) {
	if event.generation == a.call.generation && a.call.generation != 0 {
		match event.kind {
			'description' {
				match a.call.phase {
					.preparing {
						a.call.phase = .outgoing
						set_voice_deadline(mut a, voice_ring_seconds, 'No answer', 'hangup')
						publish_voice_signal(mut a, 'ring', event.value)
					}
					.answering {
						a.call.phase = .connecting
						set_voice_deadline(mut a, 25, 'Could not connect the call', 'hangup')
						publish_voice_signal(mut a, 'accept', event.value)
					}
					else {}
				}
			}
			'connected' {
				if a.call.phase == .connecting {
					volt_cancel_timer(a.call.deadline)
					a.call.phase = .connected
					publish_voice_signal(mut a, 'connected', '')
					update_call_speaker(mut a.call, true)
				}
			}
			'video' {
				a.call.video = event.value
				update_call_speaker(mut a.call, false)
			}
			'camera_done' {
				a.call.camera_pending = false
			}
			'speaker_done' {
				a.call.speaker_pending = false
				if event.value == '' {
					show_voice_notice(mut a, 'Could not switch call audio')
				} else {
					a.call.speaker_on = event.value == 'true'
				}
				if a.call.wants_speaker() != a.call.speaker_request {
					update_call_speaker(mut a.call, false)
				}
			}
			'notice' {
				show_voice_notice(mut a, event.value)
			}
			'error' {
				finish_voice_call(mut a, event.value, voice_exit_signal(a.call.phase))
			}
			else {}
		}
	}
}

struct VoiceMediaEvent {
	generation int
	kind       string
	value      string
}

struct VoiceIceServer {
	urls       []string
	username   string
	credential string
}

struct VoiceMediaOptions {
	sdp         string
	ice_servers []VoiceIceServer
	camera      bool
}

fn start_voice_media(mut a App, action string, sdp string, camera bool) {
	$if android || ios {
		api := a.api
		session := a.session_gen
		generation := a.call.generation
		spawn fn [api, session, generation, action, sdp, camera] () {
			servers := api.get[[]VoiceIceServer]('/call/ice') or { []VoiceIceServer{} }
			options := json2.encode(VoiceMediaOptions{
				sdp:         sdp
				ice_servers: servers
				camera:      camera
			})
			post(session, fn [generation, action, options] (mut a App) {
				if a.call.generation == generation {
					platform_start_voice(generation, action, options)
				}
			})
		}()
	}
}

$if ios {
	#include "@DIR/voice_call_ios.h"
}

fn C.volt_android_start_voice(generation int, script &char, action &char, argument &char)
fn C.volt_android_voice_command(generation int, action &char, argument &char)
fn C.volt_android_take_voice_event(generation &int, kind &&char) &char
fn C.volt_ios_voice_supported() bool
fn C.volt_ios_start_voice(generation int, html &char, action &char, argument &char, callback fn (int, &char, &char))
fn C.volt_ios_voice_command(generation int, action &char, argument &char)

fn platform_voice_supported() bool {
	$if android {
		return true
	} $else $if ios {
		return C.volt_ios_voice_supported()
	} $else {
		return false
	}
}

fn ios_voice_event(generation int, kind &char, value &char) {
	event := VoiceMediaEvent{
		generation: generation
		kind:       unsafe { cstring_to_vstring(kind) }
		value:      unsafe { cstring_to_vstring(value) }
	}
	post(-1, fn [event] (mut a App) {
		handle_voice_media_event(mut a, event)
	})
}

fn platform_start_voice(generation int, action string, argument string) {
	$if android || ios {
		page := $embed_file('voice_call.html').to_string()
		script := $embed_file('voice_call.js').to_string()
		html := page + '<script>\n' + script + '\n</script>'
		$if android {
			C.volt_android_start_voice(generation, &char(html.str), &char(action.str),
				&char(argument.str))
		} $else {
			C.volt_ios_start_voice(generation, &char(html.str), &char(action.str), &char(argument.str),
				ios_voice_event)
		}
	}
}

fn platform_voice_command(generation int, action string, argument string) {
	$if android {
		C.volt_android_voice_command(generation, &char(action.str), &char(argument.str))
	} $else $if ios {
		C.volt_ios_voice_command(generation, &char(action.str), &char(argument.str))
	}
}

fn platform_take_voice_event() ?VoiceMediaEvent {
	$if android {
		mut generation := 0
		mut kind := &char(unsafe { nil })
		value := C.volt_android_take_voice_event(&generation, &kind)
		if value != unsafe { nil } {
			// The C queue transfers ownership of these two NUL-terminated strings.
			ev := VoiceMediaEvent{
				generation: generation
				kind:       unsafe { cstring_to_vstring(kind) }
				value:      unsafe { cstring_to_vstring(value) }
			}
			C.volt_android_free_buffer(kind)
			C.volt_android_free_buffer(value)
			return ev
		}
	}
	return none
}

struct VoiceCallLayout {
	panel ui.Rect
	video ui.Rect
}

// While video is shown, the panel sits at the bottom and the call's WebView covers the area above it.
fn voice_call_layout(call VoiceCall, b ui.Rect, top f64, bottom f64) VoiceCallLayout {
	if call.minimized {
		return VoiceCallLayout{}
	}
	width := if b.width - 32 < 360 { b.width - 32 } else { 360.0 }
	video := call.shows_video()
	mut height := if video { 112.0 } else { 150.0 }
	if call.notice != '' {
		height += 36
	}
	x := (b.width - width) / 2
	if !video {
		if call.can_toggle_camera() || call.phase == .connected {
			height += 56
		}
		if call.can_minimize() {
			height += 48
		}
		return VoiceCallLayout{
			panel: ui.rect(x, (b.height - height) / 2, width, height)
		}
	}
	y := b.height - bottom - height - 16
	video_h := y - 16 - top
	return VoiceCallLayout{
		panel: ui.rect(x, y, width, height)
		video: ui.rect(0, top, b.width, if video_h > 0 { video_h } else { 0.0 })
	}
}

fn voice_video_frame(layout VoiceCallLayout) string {
	video := layout.video
	if video.width <= 0 || video.height <= 0 {
		return ''
	}
	return '${video.x},${video.y},${video.width},${video.height}'
}

// Keep the call's WebView over the video area, or shrink it while no video is shown.
fn sync_voice_video(mut a App, b ui.Rect, top f64) {
	if a.call.phase == .idle {
		return
	}
	frame := voice_video_frame(voice_call_layout(a.call, b, top, a.bottom_inset))
	if frame != a.call.video_frame {
		a.call.video_frame = frame
		platform_voice_command(a.call.generation, 'video_frame', frame)
	}
}

struct VideoCallControl {
	id      string
	name    string
	icon    string
	symbol  string
	active  bool
	pending bool
}

fn video_call_controls(call VoiceCall, panel ui.Rect) []ui.Element {
	mut controls := []VideoCallControl{}
	if call.phase == .connected {
		controls << VideoCallControl{
			id:     'call_mute'
			name:   if call.muted { tr('Unmute') } else { tr('Mute') }
			icon:   if call.muted { 'mic_off' } else { 'mic' }
			symbol: if call.muted { 'mic.slash' } else { 'mic' }
			active: call.muted
		}
	}
	if call.can_toggle_camera() {
		sharing := call.local_camera_on()
		controls << VideoCallControl{
			id:      'call_camera'
			name:    if sharing { tr('Stop video') } else { tr('Start video') }
			icon:    if sharing { 'video' } else { 'video_off' }
			symbol:  if sharing { 'video' } else { 'video.slash' }
			active:  sharing
			pending: call.camera_pending
		}
	}
	if call.phase == .connected {
		controls << VideoCallControl{
			id:      'call_speaker'
			name:    if call.speaker_on { tr('Turn speaker off') } else { tr('Turn speaker on') }
			icon:    'speaker'
			symbol:  'speaker.wave.2'
			active:  call.speaker_on
			pending: call.speaker_pending
		}
	}
	if call.can_minimize() {
		controls << VideoCallControl{
			id:     'call_minimize'
			name:   tr('Back to chat')
			icon:   'back'
			symbol: 'chevron.left'
		}
	}
	controls << VideoCallControl{
		id:     'call_hangup'
		name:   tr('Hang up')
		icon:   'hangup'
		symbol: 'phone.down'
	}
	size := 44.0
	gap := 8.0
	row_width := size * controls.len + gap * (controls.len - 1)
	x := panel.x + (panel.width - row_width) / 2
	y := panel.y + panel.height - 12 - size
	mut buttons := []ui.Element{cap: controls.len}
	for i, control in controls {
		path := $if android { 'drawable:volt_${control.icon}' } $else { 'symbol:${control.symbol}' }
		bg := if control.id == 'call_hangup' {
			theme().danger
		} else if control.active {
			theme().text
		} else {
			theme().input
		}
		fg := if control.id == 'call_hangup' {
			theme().nav
		} else if control.pending {
			theme().dim
		} else if control.active {
			theme().nav
		} else {
			theme().text
		}
		frame := ui.rect(x + i * (size + gap), y, size, size)
		image := ui.Element{
			...ui.image('', path, ui.rect(11, 11, 22, 22))
			text_style: style(fg, 22, false)
		}
		buttons << ui.Element{
			...ui.button_view(control.id, frame, box(bg, size / 2), [image])
			accessibility_label: control.name
			enabled:             !control.pending
		}
	}
	return buttons
}

fn voice_call_view(call VoiceCall, notice string, b ui.Rect, top f64, bottom f64) ui.Element {
	if call.phase == .choosing {
		width := if b.width - 32 < 360 { b.width - 32 } else { 360.0 }
		x := (b.width - width) / 2
		y := (b.height - 180) / 2
		return ui.view('voice_call', b, box(theme().nav, 0), [
			ui.view('call_panel', ui.rect(x, y, width, 180), box(theme().panel, 12), []ui.Element{}),
			primary_button('call_start_voice', tr('Start voice call'), ui.rect(x + 16, y + 16, width - 32, 44), true),
			primary_button('call_start_video', tr('Start video call'), ui.rect(x + 16, y + 68, width - 32, 44), true),
			ui.button('call_cancel', tr('Cancel'), ui.rect(x + 16, y + 120, width - 32, 44),
				box(theme().input, 8), centered(theme().text, 16, true)),
		])
	}
	panel := voice_call_layout(call, b, top, bottom).panel
	video := call.shows_video()
	width := panel.width
	x := panel.x
	y := panel.y
	incoming := call.phase == .incoming
	connected := call.phase == .connected
	title := match call.phase {
		.preparing { tr('Opening microphone…') }
		.outgoing { tr('Calling {name}…').replace('{name}', call.name) }
		.incoming { tr('Incoming call from {name}').replace('{name}', call.name) }
		.answering, .connecting { tr('Connecting to {name}…').replace('{name}', call.name) }
		.connected { tr('In call with {name}').replace('{name}', call.name) }
		.idle, .choosing { error_text(notice) }
	}
	mut button_y := y + 84
	button_w := (width - 48) / 2
	mut children := [
		ui.view('call_panel', panel, box(theme().panel, 12), []ui.Element{}),
		label(title, ui.rect(x + 12, y + if video { 4.0 } else { 20.0 }, width - 24,
			if video { 48.0 } else { 54.0 }), ui.TextStyle{
			color:  theme().text
			size:   17
			bold:   true
			align:  .center
			valign: .middle
			lines:  2
		}),
	]
	if call.notice != '' {
		notice_style := ui.TextStyle{
			color:  theme().accent_text
			size:   14
			align:  .center
			valign: .middle
			lines:  2
		}
		children << label(error_text(call.notice), ui.rect(x + 12, y + if video {
			52.0
		} else {
			78.0
		},
			width - 24, 34), notice_style)
		button_y += 36
	}
	if video {
		children << video_call_controls(call, panel)
		return ui.view('voice_call', b, box(0, 0), children)
	}
	if incoming {
		children << primary_button('call_accept', tr('Accept'), ui.rect(x + 16, button_y, button_w, 44), true)
	} else if connected {
		children << ui.button('call_mute', if call.muted { tr('Unmute') } else { tr('Mute') },
			ui.rect(x + 16, button_y, button_w, 44), box(theme().input, 8), centered(theme().text, 16, true))
	}
	if call.phase == .idle {
		children << primary_button('call_close', tr('Close'), ui.rect(x + 16, button_y, width - 32, 44), true)
	} else {
		frame := if incoming || connected {
			ui.rect(x + 32 + button_w, button_y, button_w, 44)
		} else {
			ui.rect(x + 16, button_y, width - 32, 44)
		}
		children << ui.button(if incoming { 'call_reject' } else { 'call_hangup' },
			if incoming { tr('Decline') } else { tr('Hang up') }, frame, box(theme().danger, 8),
			centered(theme().nav, 14, true))
	}
	if call.can_toggle_camera() {
		sharing := call.local_camera_on()
		bg := if sharing { theme().text } else { theme().input }
		fg := if sharing {
			theme().nav
		} else {
			theme().text
		}
		children << ui.button('call_camera', if sharing {
			tr('Stop video')
		} else {
			tr('Start video')
		},
			ui.rect(x + 16, button_y + 56, if connected { button_w } else { width - 32 }, 44), box(bg, 8),
			centered(if call.camera_pending { theme().dim } else { fg }, 16, true))
	}
	if connected {
		frame := if call.can_toggle_camera() {
			ui.rect(x + 32 + button_w, button_y + 56, button_w, 44)
		} else {
			ui.rect(x + 16, button_y + 56, width - 32, 44)
		}
		button := ui.button('call_speaker', tr('Speaker'), frame,
			box(if call.speaker_on { theme().text } else { theme().input }, 8),
			centered(if call.speaker_pending {
				theme().dim
			} else if call.speaker_on {
				theme().nav
			} else {
				theme().text
			},
				16, true))
		children << ui.Element{
			...button
			accessibility_label: if call.speaker_on {
				tr('Turn speaker off')
			} else {
				tr('Turn speaker on')
			}
		}
	}
	if call.can_minimize() {
		children << ui.button('call_minimize', tr('Back to chat'),
			ui.rect(x + 16, y + panel.height - 60, width - 32, 44), box(theme().input, 8),
			centered(theme().text, 16, true))
	}
	return ui.view('voice_call', b, box(theme().nav, 0), children)
}
