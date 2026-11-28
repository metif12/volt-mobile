module main

import rand
import time
import ui2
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
	muted      bool
	deadline   ui2.TimerId
	publishing bool
	delivery   chan bool
}

fn start_voice_call(mut a App) {
	if !a.chat.can_call || a.call.phase != .idle {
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
	start_voice_media(mut a, 'offer', '')
}

fn receive_voice_signal(mut a App, signal VoiceSignal) {
	if signal.call_type == 'ring' {
		remaining := signal.expires_at - time.now().unix_milli()
		if remaining <= 0 || a.call.id == signal.call_id {
			return
		}
		if a.call.phase != .idle {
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
		'call_accept' {
			if a.call.phase == .incoming {
				platform_set_call_ring(a.call.id, false)
				a.call.phase = .answering
				set_voice_deadline(mut a, 25, 'Could not connect the call', 'reject')
				start_voice_media(mut a, 'answer', a.call.offer)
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
		'call_close' {
			a.call_notice = ''
		}
		else {}
	}
}

fn voice_exit_signal(phase VoicePhase) string {
	return match phase {
		.idle, .preparing { '' }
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

fn finish_voice_call(mut a App, message string, signal string) {
	call := a.call
	if call.phase == .idle {
		return
	}
	volt_cancel_timer(call.deadline)
	if call.phase == .incoming {
		platform_set_call_ring(call.id, false)
	}
	platform_voice_command(call.generation, 'close', '')
	a.call = VoiceCall{}
	a.call_notice = message
	if signal != '' {
		spawn send_voice_terminal(a.api, call, signal)
	}
}

fn (api Api) voice_signal(call VoiceCall, kind string, description string) ! {
	api.request('POST', '/chats/${call.chat_id}/call', json2.encode({
		'call_type':   kind
		'call_id':     call.id
		'description': description
	}))!
}

fn send_voice_terminal(api Api, call VoiceCall, signal string) {
	if call.publishing {
		// Preserve order if the user hangs up while the offer or answer is in flight.
		_ := <-call.delivery
	}
	api.voice_signal(call, signal, '') or {}
}

fn publish_voice_description(mut a App, kind string, description string) {
	a.call.publishing = true
	a.call.delivery = chan bool{cap: 1}
	call := a.call
	api := a.api
	gen := a.session_gen
	spawn fn [gen, api, call, kind, description] () {
		mut failure := ''
		api.voice_signal(call, kind, description) or { failure = err.msg() }
		call.delivery <- true
		if failure != '' {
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
			continue
		}
		if event.generation != a.call.generation {
			continue
		}
		match event.kind {
			'description' {
				match a.call.phase {
					.preparing {
						a.call.phase = .outgoing
						set_voice_deadline(mut a, voice_ring_seconds, 'No answer', 'hangup')
						publish_voice_description(mut a, 'ring', event.value)
					}
					.answering {
						a.call.phase = .connecting
						set_voice_deadline(mut a, 25, 'Could not connect the call', 'hangup')
						publish_voice_description(mut a, 'accept', event.value)
					}
					else {}
				}
			}
			'connected' {
				if a.call.phase == .connecting {
					volt_cancel_timer(a.call.deadline)
					a.call.phase = .connected
				}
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
}

fn start_voice_media(mut a App, action string, sdp string) {
	$if android {
		api := a.api
		session := a.session_gen
		generation := a.call.generation
		spawn fn [api, session, generation, action, sdp] () {
			servers := api.get[[]VoiceIceServer]('/call/ice') or { []VoiceIceServer{} }
			options := json2.encode(VoiceMediaOptions{
				sdp:         sdp
				ice_servers: servers
			})
			post(session, fn [generation, action, options] (mut a App) {
				if a.call.generation == generation {
					platform_start_voice(generation, action, options)
				}
			})
		}()
	}
}

fn C.volt_android_start_voice(generation int, script &char, action &char, argument &char)
fn C.volt_android_voice_command(generation int, action &char, argument &char)
fn C.volt_android_take_voice_event(generation &int, kind &&char) &char

fn platform_start_voice(generation int, action string, argument string) {
	$if android {
		script := $embed_file('../../static/voice_call.js').to_string()
		C.volt_android_start_voice(generation, &char(script.str), &char(action.str),
			&char(argument.str))
	}
}

fn platform_voice_command(generation int, action string, argument string) {
	$if android {
		C.volt_android_voice_command(generation, &char(action.str), &char(argument.str))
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

fn voice_call_view(call VoiceCall, notice string, b ui2.Rect) ui2.Element {
	width := if b.width - 32 < 360 { b.width - 32 } else { 360.0 }
	x := (b.width - width) / 2
	y := (b.height - 150) / 2
	incoming := call.phase == .incoming
	connected := call.phase == .connected
	title := match call.phase {
		.preparing { tr('Opening microphone…') }
		.outgoing { tr('Calling {name}…').replace('{name}', call.name) }
		.incoming { tr('Incoming call from {name}').replace('{name}', call.name) }
		.answering, .connecting { tr('Connecting to {name}…').replace('{name}', call.name) }
		.connected { tr('In call with {name}').replace('{name}', call.name) }
		.idle { error_text(notice) }
	}
	button_y := y + 84
	button_w := (width - 48) / 2
	mut children := [
		ui2.view('call_panel', ui2.rect(x, y, width, 150), box(c_panel, 12), []ui2.Element{}),
		label(title, ui2.rect(x + 12, y + 20, width - 24, 54), ui2.TextStyle{
			color:  c_text
			size:   17
			bold:   true
			align:  .center
			valign: .middle
			lines:  2
		}),
	]
	if incoming {
		children << primary_button('call_accept', tr('Accept'), ui2.rect(x + 16, button_y, button_w, 44), true)
	} else if connected {
		children << ui2.button('call_mute', if call.muted { tr('Unmute') } else { tr('Mute') },
			ui2.rect(x + 16, button_y, button_w, 44), box(c_input, 8), centered(c_text, 16, true))
	}
	if call.phase == .idle {
		children << primary_button('call_close', tr('Close'), ui2.rect(x + 16, button_y, width - 32, 44), true)
	} else {
		frame := if incoming || connected {
			ui2.rect(x + 32 + button_w, button_y, button_w, 44)
		} else {
			ui2.rect(x + 16, button_y, width - 32, 44)
		}
		children << ui2.button(if incoming { 'call_reject' } else { 'call_hangup' },
			if incoming { tr('Decline') } else { tr('Hang up') }, frame, box(c_danger, 8),
			centered(c_text, 14, true))
	}
	return ui2.view('voice_call', b, box(c_nav, 0), children)
}
