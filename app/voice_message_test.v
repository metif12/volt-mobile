// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

fn test_voice_manifest_from_web_renders_as_voice_message() {
	msg := msg_item(ApiMsg{ id: 18, chat_id: 4 },
		'volt:file:v1:{"id":7,"name":"voice-message.wav","mime":"audio/wav","is_voice":true,"size":32044,"duration_ms":1000}')
	assert msg.file.is_voice_message()
	assert !msg.file.shows_inline()
	assert msg.text == 'Voice message'
	assert voice_duration_label(msg.file.duration_ms) == '0:01'

	mobile := parse_file_message(file_message_text(FileManifest{
		id:          8
		name:        'voice-message.wav'
		size:        32044
		mime:        'audio/wav'
		is_voice:    true
		duration_ms: 1000
	})) or { panic('invalid voice manifest') }
	assert mobile.is_voice_message()
	assert !(FileInfo{ ...mobile, ephemeral: true }).is_voice_message()
	assert !(FileInfo{ ...mobile, duration_ms: 120001 }).is_voice_message()
}

fn test_voice_duration_checks_wav_chunks_and_pcm_format() {
	// A metadata chunk with one byte of padding separates fmt and data.
	mut wav := 'RIFF\x6e\x1f\x00\x00WAVEfmt \x10\x00\x00\x00\x01\x00\x01\x00\x80\x3e\x00\x00\x00\x7d\x00\x00\x02\x00\x10\x00JUNK\x01\x00\x00\x00x\x00data\x40\x1f\x00\x00'.bytes()
	wav << []u8{len: 8000}
	assert voice_message_duration(wav) == 250
	assert voice_message_duration(wav[..wav.len - 2]) == 0
	wav[22] = 2
	assert voice_message_duration(wav) == 0
}

fn test_voice_messages_disappear_only_from_private_conversations() {
	assert voice_upload_ephemeral(ChatItem{ id: 1, is_dm: true, private: true })
	assert voice_upload_ephemeral(ChatItem{ id: 2, private: true })
	assert !voice_upload_ephemeral(ChatItem{ id: 3, is_dm: true, is_saved: true, private: true })
	assert !voice_upload_ephemeral(ChatItem{ id: 4 })
	file := FileInfo{ id: 7, size: 8044, duration_ms: 250 }
	mut wav := 'RIFF\x64\x1f\x00\x00WAVEfmt \x10\x00\x00\x00\x01\x00\x01\x00\x80\x3e\x00\x00\x00\x7d\x00\x00\x02\x00\x10\x00data\x40\x1f\x00\x00'.bytes()
	wav << []u8{len: 8000}
	assert valid_voice_copy(wav, file)
	assert !valid_voice_copy(wav[..wav.len - 2], file)
	assert local_voice_path(5, 4, 7).ends_with('voice/5/4_7.wav')
}
