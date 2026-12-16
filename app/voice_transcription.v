// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import math
import os
import ui

$if ios {
	#include "@DIR/voice_transcription_ios.h"
}

fn C.volt_android_voice_transcription(id int, path &char)
fn C.volt_android_download_transcript_model(id int)
fn C.volt_ios_start_transcription(id int, path &char, cb fn (int, int, &char))
fn C.volt_ios_cancel_transcription(id int)

enum VoiceTranscriptPhase {
	transcribing
	model_offer
	downloading_model
}

struct VoiceTranscript {
	id         int
	message_id int
	file_id    int
mut:
	path                  string
	text                  string
	done                  bool
	failed                bool
	timeout               ui.TimerId
	phase                 VoiceTranscriptPhase
	progress              int
	model_download_failed bool
}

fn transcribe_voice_message(mut a App, message_id int) {
	if !voice_media_available() || a.screen != .chat || a.voice_transcript.id != 0 {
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
	a.voice_next_id++
	request := a.voice_next_id
	a.voice_transcript = VoiceTranscript{
		id:         request
		message_id: msg.id
		file_id:    msg.file.id
	}
	set_voice_transcript_timeout(mut a, request, 180)
	c := a.crypto()
	gen := a.session_gen
	recoverable := !a.chat.is_saved
	spawn fn [c, msg, request, gen, recoverable] () {
		mut cr := c
		path := new_voice_path()
		saved := cr.download_voice_message(gen, msg.chat_id, msg.file, path, recoverable)
		post(-1, fn [request, path, saved] (mut a App) {
			if a.voice_transcript.id != request || a.voice_transcript.done || !saved
				|| !platform_foreground() {
				os.rm(path) or {}
				finish_voice_transcript(mut a, request, 0, '')
				return
			}
			a.voice_transcript.path = path
			$if android {
				C.volt_android_voice_transcription(request, &char(path.str))
			} $else $if ios {
				C.volt_ios_start_transcription(request, &char(path.str), ios_transcript_result)
			}
		})
	}()
}

fn set_voice_transcript_timeout(mut a App, request int, seconds f64) {
	volt_cancel_timer(a.voice_transcript.timeout)
	a.voice_transcript.timeout = volt_after(seconds, fn [request] () {
		mut a := app()
		finish_voice_transcript(mut a, request, 0, '')
		volt_refresh()
	})
}

fn download_voice_transcript_model(mut a App) {
	$if android {
		if a.voice_transcript.done || a.voice_transcript.phase != .model_offer {
			return
		}
		a.voice_transcript.phase = .downloading_model
		a.voice_transcript.progress = 0
		C.volt_android_download_transcript_model(a.voice_transcript.id)
	}
}

fn voice_transcript_event(mut a App, request int, kind string, value string) {
	if a.voice_transcript.id != request || request == 0 || a.voice_transcript.done {
		return
	}
	match kind {
		'transcript_model_offer', 'transcript_model_failed' {
			volt_cancel_timer(a.voice_transcript.timeout)
			a.voice_transcript.timeout = ui.TimerId(0)
			a.voice_transcript.phase = .model_offer
			a.voice_transcript.model_download_failed = kind == 'transcript_model_failed'
		}
		'transcript_model_progress' {
			a.voice_transcript.progress = value.int()
		}
		'transcript_started' {
			a.voice_transcript.phase = .transcribing
			set_voice_transcript_timeout(mut a, request, 900)
		}
		'transcript_unsupported' {
			finish_voice_transcript(mut a, request, -3, '')
		}
		'transcript_ready' {
			finish_voice_transcript(mut a, request, 1, value)
		}
		'transcript_failed' {
			finish_voice_transcript(mut a, request, 0, '')
		}
		else {}
	}
}

fn stop_voice_transcript_job(mut a App) {
	volt_cancel_timer(a.voice_transcript.timeout)
	if a.voice_transcript.path == '' {
		return
	}
	request := a.voice_transcript.id
	$if android {
		C.volt_android_voice_transcription(request, &char(c''))
	} $else $if ios {
		C.volt_ios_cancel_transcription(request)
	}
	os.rm(a.voice_transcript.path) or {}
	a.voice_transcript.path = ''
}

fn close_voice_transcript(mut a App) {
	if a.voice_transcript.id != 0 {
		stop_voice_transcript_job(mut a)
		a.voice_transcript = VoiceTranscript{}
	}
}

fn finish_voice_transcript(mut a App, request int, status int, text string) {
	if a.voice_transcript.id != request || request == 0 || a.voice_transcript.done {
		return
	}
	stop_voice_transcript_job(mut a)
	a.voice_transcript.done = true
	a.voice_transcript.failed = status != 1
	a.voice_transcript.text = match status {
		1 {
			if text == '' { tr('No speech detected') } else { text }
		}
		-1 { 'Allow speech recognition in Settings to transcribe voice messages.' }
		-2 { 'On-device speech recognition is unavailable for your system language.' }
		-3 { 'Voice transcription needs 64-bit Android and at least 3 GiB of system memory.' }
		else { 'Could not transcribe this recording. Try again.' }
	}
}

fn ios_transcript_result(id int, status int, text &char) {
	mut a := app()
	result := unsafe { cstring_to_vstring(text).clone() }
	finish_voice_transcript(mut a, id, status, result)
	volt_refresh()
}

fn voice_transcript_view(state VoiceTranscript, bounds ui.Rect) ui.Element {
	width := math.min(440.0, bounds.width - 2 * pad)
	offer := !state.done && state.phase == .model_offer
	text_style := style(if state.failed { theme().danger } else { theme().text }, 15, false)
	text := if state.done {
		if state.failed { error_text(state.text) } else { state.text }
	} else {
		match state.phase {
			.model_offer {
				warning := tr('Download Whisper Medium (about 540 MB) from GitHub to transcribe English and Russian on this device. Volt saves the model for future use.')
				if state.model_download_failed {
					tr('Could not download the model. Try again.') + '\n' + warning
				} else {
					warning
				}
			}
			.downloading_model {
				if state.progress == 100 {
					tr('Saving…')
				} else {
					'${tr('Downloading model…')} ${state.progress}%'
				}
			}
			.transcribing {
				tr('Transcribing…')
			}
		}
	}
	lines := volt_wrap_text_to_width(text, text_style, width - 32)
	body_h := math.min(bounds.height * 0.48, 22.0 * f64(lines.len) + 8.0)
	height := body_h + 108.0
	mut body := []ui.Element{cap: lines.len}
	for i, line in lines {
		body << label(line, ui.rect(0, f64(i) * 22, width - 32, 22), text_style)
	}
	action_y := 56 + body_h
	button_w := (width - 40) / 2
	actions := if offer {
		[
			ui.button('download_transcript_model', tr('Download model'),
				ui.rect(16, action_y, button_w, 40), box(theme().input, 8), centered(theme().text, 14, true)),
			ui.button('close_voice_transcript', tr('Cancel'),
				ui.rect(24 + button_w, action_y, button_w, 40), box(theme().input, 8),
				centered(theme().text, 14, true)),
		]
	} else {
		[
			ui.button('close_voice_transcript', if state.done { tr('Close') } else { tr('Cancel') },
				ui.rect(16, action_y, width - 32, 40), box(theme().input, 8), centered(theme().text, 15, true)),
		]
	}
	return ui.view('voice_transcript_dialog', bounds, ui.BoxStyle{ transparent: true }, [
		ui.Element{
			...ui.button('close_voice_transcript_backdrop', '', bounds, ui.BoxStyle{
				transparent: true
			}, ui.TextStyle{})
			accessibility_role: 'presentation'
		},
		ui.view('voice_transcript_panel', ui.rect((bounds.width - width) / 2,
			(bounds.height - height) / 2, width, height), box(theme().panel, 12), [
			label(tr('Voice message transcript'), ui.rect(16, 6, width - 32, 40),
				ui.TextStyle{ color: theme().text, size: 16, bold: true, lines: 2, valign: .middle }),
			ui.scroll('voice_transcript_text:${state.id}', ui.rect(16, 48, width - 32, body_h), theme().panel,
				body),
			...actions,
		]),
	])
}
