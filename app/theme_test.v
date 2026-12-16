// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import os
import ui

fn test_theme_switch_persists_and_updates_settings_and_chat() {
	dir := os.join_path(os.temp_dir(), 'volt_theme_test_${os.getpid()}')
	mut a := app()
	defer {
		os.rmdir_all(dir) or {}
		a.dark_theme = true
		a.theme_save_failed = false
	}
	assert load_dark_theme(dir)
	for dark in [true, false] {
		assert a.dark_theme == dark
		assert load_dark_theme(dir) == dark
		palette := if dark { dark_palette } else { light_palette }
		rows := settings_screen(mut a, ui.rect(0, 0, 360, 780), 0).last().children
		row := rows.filter(it.children.any(it.id == 'dark_theme'))[0]
		assert row.box.bg == palette.panel
		assert row.children.last().checked == dark
		assert row.children.first().text_style.color == palette.text
		assert chat_panel_color('') == palette.bg
		assert message_bubble_style(true, 0, false).bg == palette.outgoing
		toggle_dark_theme(mut a, dir)
		assert !a.theme_save_failed
	}
	assert load_dark_theme(dir)
	toggle_dark_theme(mut a, os.join_path(dir, theme_file))
	assert a.theme_save_failed
	assert a.dark_theme
}
