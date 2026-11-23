module main

import math
import os
import ui2

$if ios {
	#include "@DIR/voice_transcription_ios.h"
}

fn C.volt_android_voice_transcription(id int, path &char)
fn C.volt_ios_start_transcription(id int, path &char, cb fn (int, int, &char))
fn C.volt_ios_cancel_transcription(id int)

struct VoiceTranscript {
	id         int
	message_id int
	file_id    int
mut:
	path    string
	text    string
	done    bool
	failed  bool
	timeout ui2.TimerId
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
		timeout:    volt_after(180, fn [request] () {
			mut a := app()
			finish_voice_transcript(mut a, request, 0, '')
			volt_refresh()
		})
	}
	c := a.crypto()
	spawn fn [c, msg, request] () {
		mut cr := c
		path := new_voice_path()
		saved := cr.download_voice_message(msg.chat_id, msg.file, path)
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
		else { 'Could not transcribe this recording. Try again.' }
	}
}

fn ios_transcript_result(id int, status int, text &char) {
	mut a := app()
	result := unsafe { cstring_to_vstring(text).clone() }
	finish_voice_transcript(mut a, id, status, result)
	volt_refresh()
}

fn voice_transcript_view(state VoiceTranscript, bounds ui2.Rect) ui2.Element {
	width := math.min(440.0, bounds.width - 2 * pad)
	text_style := style(if state.failed { c_danger } else { c_text }, 15, false)
	text := if !state.done {
		tr('Transcribing…')
	} else if state.failed {
		error_text(state.text)
	} else {
		state.text
	}
	lines := volt_wrap_text_to_width(text, text_style, width - 32)
	body_h := math.min(bounds.height * 0.48, 22.0 * f64(lines.len) + 8.0)
	height := body_h + 108.0
	mut body := []ui2.Element{cap: lines.len}
	for i, line in lines {
		body << label(line, ui2.rect(0, f64(i) * 22, width - 32, 22), text_style)
	}
	return ui2.view('voice_transcript_dialog', bounds, ui2.BoxStyle{ transparent: true }, [
		ui2.Element{
			...ui2.button('close_voice_transcript_backdrop', '', bounds, ui2.BoxStyle{
				transparent: true
			}, ui2.TextStyle{})
			accessibility_role: 'presentation'
		},
		ui2.view('voice_transcript_panel', ui2.rect((bounds.width - width) / 2,
			(bounds.height - height) / 2, width, height), box(c_panel, 12), [
			label(tr('Voice message transcript'), ui2.rect(16, 6, width - 32, 40),
				ui2.TextStyle{ color: c_text, size: 16, bold: true, lines: 2, valign: .middle }),
			ui2.scroll('voice_transcript_text:${state.id}', ui2.rect(16, 48, width - 32, body_h), c_panel,
				body),
			ui2.button('close_voice_transcript', if state.done { tr('Close') } else { tr('Cancel') },
				ui2.rect(16, 56 + body_h, width - 32, 40), box(c_input, 8),
				centered(c_text, 15, true)),
		]),
	])
}
