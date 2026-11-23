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
