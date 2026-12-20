// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import math
import ui

const sticker_cell = 72.0
const sticker_size = 56.0
const sticker_picker_h = 232.0
const sticker_section_h = 26.0
const sticker_manage_h = 40.0

// The app ships the server's emote images, so a built-in sticker is the same
// `:name:` message the web sends; alone in a message it renders large.
// Stickers from installed packs go out as `<s:name:id>` (sticker_packs.v).
fn sticker_names(emotes map[string]bool) []string {
	mut names := emotes.keys()
	names.sort()
	return names
}

fn sticker_picker_available(a &App) bool {
	return a.emotes.len > 0 || a.stickers.loaded || emoji_available()
}

fn toggle_sticker_picker(mut a App) {
	a.sticker_picker = !a.sticker_picker && sticker_picker_available(a) && a.screen == .chat
	if a.sticker_picker {
		volt_dismiss_keyboard()
		if !a.stickers.loaded {
			load_sticker_packs(mut a)
		}
	}
}

fn send_sticker(mut a App, name string) {
	if !a.sticker_picker || !a.emotes[name] {
		return
	}
	a.sticker_picker = false
	send_text(mut a, ':${name}:')
}

fn sticker_section(title string, y f64, width f64) ui.Element {
	return label(title, ui.rect(10, y + 6, width - 20, sticker_section_h - 6), style(theme().dim, 11, true))
}

// sticker_picker is the tabbed panel: stickers or the emoji selector.
fn sticker_picker(a App, frame ui.Rect) ui.Element {
	tabs := ui.view('panel_tabs', ui.rect(0, 0, frame.width, panel_tabs_h),
		ui.BoxStyle{ transparent: true }, [
		panel_tab_button('panel_tab:stickers', tr('Stickers'), ui.rect(0, 0, frame.width / 2,
			panel_tabs_h), a.panel_tab == .stickers),
		panel_tab_button('panel_tab:emoji', tr('Emoji'), ui.rect(frame.width / 2, 0, frame.width / 2,
			panel_tabs_h), a.panel_tab == .emoji),
	])
	content := if a.panel_tab == .emoji {
		emoji_picker(a, ui.rect(0, panel_tabs_h, frame.width, frame.height - panel_tabs_h))
	} else {
		sticker_tab_grid(a, ui.rect(0, panel_tabs_h, frame.width, frame.height - panel_tabs_h))
	}
	return ui.view('sticker_picker', frame, field_box(), [tabs, content])
}

fn sticker_tab_grid(a App, frame ui.Rect) ui.Element {
	columns := math.max(1, int(frame.width / sticker_cell))
	cell_w := frame.width / columns
	mut cells := []ui.Element{}
	cells << ui.button('open_sticker_packs', tr('Sticker packs') + '  ›', ui.rect(6, 4,
		frame.width - 12, sticker_manage_h - 8), ui.BoxStyle{ transparent: true, radius: 8 },
		style(theme().accent_text, 14, false))
	mut y := sticker_manage_h
	for pack in a.stickers.installed {
		if pack.stickers.len == 0 {
			continue
		}
		cells << sticker_section(pack.name, y, frame.width)
		y += sticker_section_h
		for i, sticker in pack.stickers {
			x := f64(i % columns) * cell_w
			cy := y + f64(i / columns) * sticker_cell
			image := sticker_view(sticker.id, sticker.name, ui.rect((cell_w - sticker_size) / 2,
				(sticker_cell - sticker_size) / 2, sticker_size, sticker_size))
			cells << ui.Element{
				...ui.button_view('custom_sticker:${sticker.id}', ui.rect(x, cy, cell_w, sticker_cell),
					ui.BoxStyle{ transparent: true, radius: 9 }, [image])
				accessibility_label: sticker.name
			}
		}
		y += f64((pack.stickers.len + columns - 1) / columns) * sticker_cell
	}
	names := sticker_names(a.emotes)
	if names.len > 0 && y > sticker_manage_h {
		cells << sticker_section(tr('Built-in'), y, frame.width)
		y += sticker_section_h
	}
	for i, name in names {
		x := f64(i % columns) * cell_w
		cy := y + f64(i / columns) * sticker_cell
		image := ui.image('', 'asset:emotes/${name}.webp', ui.rect((cell_w - sticker_size) / 2,
			(sticker_cell - sticker_size) / 2, sticker_size, sticker_size))
		cells << ui.Element{
			...ui.button_view('sticker:${name}', ui.rect(x, cy, cell_w, sticker_cell),
				ui.BoxStyle{ transparent: true, radius: 9 }, [image])
			accessibility_label: name
		}
	}
	y += f64((names.len + columns - 1) / columns) * sticker_cell
	cells << scroll_extent(y)
	return ui.Element{
		...ui.scroll('sticker_grid', frame, theme().input, cells)
		box: ui.BoxStyle{ transparent: true }
	}
}
