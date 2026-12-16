// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import ui

fn test_composer_wraps_cyrillic_and_keeps_blank_lines() {
	text_style := style(theme().text, composer_font_size, false)
	width := ui.measure_text_width('абв', text_style)
	runes := 'абвгде\r\n\n🙂\n'.runes()
	rows := composer_rows(runes, width, text_style)
	assert rows.map(runes[it.start..it.end].string()) == ['абв', 'где', '', '🙂', '']
}

fn test_composer_wraps_at_word_boundaries() {
	text_style := style(theme().text, composer_font_size, false)
	width := ui.measure_text_width('one two', text_style)
	runes := 'one two  three'.runes()
	rows := composer_rows(runes, width, text_style)
	assert rows.map(runes[it.start..it.end].string()) == ['one two', 'three']
}
