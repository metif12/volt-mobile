// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

fn test_mp3_layer_three_header_after_id3() {
	frame := [u8(0xff), 0xfb, 0x90, 0x64]
	assert is_mp3(frame)
	assert is_mp3([u8(`I`), `D`, `3`, 3, 0, 0, 0, 0, 0, 2, 0, 0, 0xff, 0xfb, 0x90, 0x64])
	assert !is_mp3([u8(`I`), `D`, `3`, 3, 0, 0, 0, 0, 0, 127, 0xff, 0xfb, 0x90, 0x64])
	assert !is_mp3([u8(`I`), `D`, `3`, 3, 0, 0, 0, 0, 0, 255, 0xff, 0xfb, 0x90, 0x64])
	assert !is_mp3([u8(0xff), 0xfd, 0x90, 0x64])
}

fn test_music_manifest_needs_ephemeral_audio() {
	manifest := FileManifest{
		id:        6
		ephemeral: true
		is_music:  true
		mime:      music_mime
		size:      inline_music_limit
		title:     'Music title'
	}
	file := parse_file_message(file_message_text(manifest)) or { panic('Expected a manifest') }
	assert file.is_music_message()
	assert file_row_text(file) == 'Music title'
	assert !FileInfo{ ...file, ephemeral: false }.is_music_message()
	assert !FileInfo{ ...file, size: inline_music_limit + 1 }.is_music_message()
	assert !FileInfo{ ...file, chunked: true }.is_music_message()
	chunked := FileInfo{
		...file
		size:    20 * 1024 * 1024
		chunked: true
		digest:  'a'.repeat(64)
	}
	assert chunked.is_music_message()
	assert !FileInfo{ ...chunked, size: chunked.size + 1 }.is_music_message()
	assert music_file_key(2, 3, false) != music_file_key(2, 3, true)
}

fn test_music_next_index_follows_the_repeat_mode() {
	assert music_next_index(0, 3, .off, false) == 1
	assert music_next_index(2, 3, .off, false) == -1
	assert music_next_index(2, 3, .all, false) == 0
	assert music_next_index(1, 3, .one, false) == 1
	// The next button moves on in every mode and wraps around.
	assert music_next_index(1, 3, .one, true) == 2
	assert music_next_index(2, 3, .off, true) == 0
	assert music_next_index(-1, 3, .all, false) == -1
}
