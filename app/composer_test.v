module main

import ui2

fn test_composer_wraps_cyrillic_and_keeps_blank_lines() {
	text_style := style(c_text, composer_font_size, false)
	width := ui2.measure_text_width('абв', text_style)
	runes := 'абвгде\r\n\n🙂\n'.runes()
	rows := composer_rows(runes, width, text_style)
	assert rows.map(runes[it.start..it.end].string()) == ['абв', 'где', '', '🙂', '']
}

fn test_composer_wraps_at_word_boundaries() {
	text_style := style(c_text, composer_font_size, false)
	width := ui2.measure_text_width('one two', text_style)
	runes := 'one two  three'.runes()
	rows := composer_rows(runes, width, text_style)
	assert rows.map(runes[it.start..it.end].string()) == ['one two', 'three']
}

fn test_android_composer_preserves_newlines_and_unicode_edits() {
	mut bytes := 'Привет'.bytes()
	bytes << u8(android_key_enter)
	bytes << u8(android_key_enter)
	bytes << '🙂'.bytes()
	bytes << u8(android_key_backspace)
	bytes << 'мир'.bytes()
	input := decode_android_input(bytes, true)
	assert input.text == 'Привет\n\nмир'
	assert input.backspace == 0
	assert !input.enter
}

fn test_android_enter_still_submits_single_line_fields() {
	mut bytes := 'login'.bytes()
	bytes << u8(android_key_enter)
	input := decode_android_input(bytes, false)
	assert input.text == 'login'
	assert input.enter
}
