// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import ui

const display_name_field = 'account_display_name'

struct DisplayNameSettings {
mut:
	value  string
	loaded bool
	busy   bool
	error  string
}

fn (a &App) visible_name() string {
	return if a.display_name.value == '' { a.username } else { a.display_name.value }
}

fn save_display_name(mut a App) {
	if a.screen != .settings || a.display_name.busy || !a.display_name.loaded {
		return
	}
	name := volt_text(display_name_field).trim_space()
	if name.runes().len > 64 || name.bytes().any(it < 32 || it == 127) {
		a.display_name.error = 'Enter a display name on one line with at most 64 characters.'
		return
	}
	volt_dismiss_keyboard()
	update_display_name(mut a, name)
}

fn update_display_name(mut a App, change ?string) {
	if a.display_name.busy || a.api.token == '' {
		return
	}
	a.display_name.busy = true
	a.display_name.error = ''
	if change == none {
		a.display_name.loaded = false
	}
	api := a.api
	gen := a.session_gen
	spawn fn [api, gen, change] () {
		value := api.display_name(change) or {
			message := if change == none {
				'Could not load the display name.'
			} else {
				'Could not save the display name. Try again.'
			}
			post(gen, fn [message] (mut a App) {
				a.display_name.busy = false
				a.display_name.error = message
			})
			return
		}
		post(gen, fn [value] (mut a App) {
			a.display_name = DisplayNameSettings{ value: value, loaded: true }
			if a.screen == .settings {
				volt_set_text(display_name_field, value)
			}
		})
	}()
}

fn display_name_setting(a &App, frame ui.Rect) ui.Element {
	width := frame.width - 28
	state := a.display_name
	title := tr('Display name')
	mut children := [
		label(title, ui.rect(14, 10, width, 23), style(theme().text, 15, true)),
		ui.Element{
			...ui.text_field_with_submit(display_name_field, 'save_display_name', a.username,
				state.value, ui.rect(14, 38, width, 42), field_box(), style(theme().text, 15, false),
				ui.keyboard_default)
			accessibility_label: title
			autocorrect:         false
			enabled:             state.loaded && !state.busy
		},
	]
	notice := if state.error == '' {
		tr('Leave blank to show your username.')
	} else {
		error_text(state.error)
	}
	children << label(notice, ui.rect(14, 86, width, 38), ui.TextStyle{
		color: if state.error == '' { theme().dim } else { theme().danger }
		size:  13
		lines: 2
	})
	if state.loaded {
		children << primary_button('save_display_name', if state.busy {
			tr('Saving…')
		} else {
			tr('Save')
		},
			ui.rect(14, 130, width, 44), !state.busy)
	} else if state.busy {
		children << label(tr('Loading…'), ui.rect(14, 130, width, 44), style(theme().dim, 14, false))
	} else {
		children << primary_button('retry_display_name', tr('Retry'), ui.rect(14, 130, width, 44), true)
	}
	return ui.view('display_name_setting', ui.rect(frame.x, frame.y, frame.width, 188),
		bordered_box(theme().panel, 10, theme().line), children)
}
