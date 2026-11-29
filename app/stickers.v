module main

import math
import ui2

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
	return a.emotes.len > 0 || a.stickers.loaded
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

fn sticker_section(title string, y f64, width f64) ui2.Element {
	return label(title, ui2.rect(10, y + 6, width - 20, sticker_section_h - 6), style(c_dim, 11, true))
}

fn sticker_picker(a App, frame ui2.Rect) ui2.Element {
	columns := math.max(1, int(frame.width / sticker_cell))
	cell_w := frame.width / columns
	mut cells := []ui2.Element{}
	cells << ui2.button('open_sticker_packs', tr('Sticker packs') + '  ›', ui2.rect(6, 4,
		frame.width - 12, sticker_manage_h - 8), ui2.BoxStyle{ transparent: true, radius: 8 },
		style(c_accent_text, 14, false))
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
			image := sticker_view(sticker.id, sticker.name, ui2.rect((cell_w - sticker_size) / 2,
				(sticker_cell - sticker_size) / 2, sticker_size, sticker_size))
			cells << ui2.Element{
				...ui2.button_view('custom_sticker:${sticker.id}', ui2.rect(x, cy, cell_w, sticker_cell),
					ui2.BoxStyle{ transparent: true, radius: 9 }, [image])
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
		image := ui2.image('', 'asset:emotes/${name}.webp', ui2.rect((cell_w - sticker_size) / 2,
			(sticker_cell - sticker_size) / 2, sticker_size, sticker_size))
		cells << ui2.Element{
			...ui2.button_view('sticker:${name}', ui2.rect(x, cy, cell_w, sticker_cell),
				ui2.BoxStyle{ transparent: true, radius: 9 }, [image])
			accessibility_label: name
		}
	}
	y += f64((names.len + columns - 1) / columns) * sticker_cell
	cells << scroll_extent(y)
	return ui2.Element{
		...ui2.scroll('sticker_picker', frame, c_input, cells)
		box: field_box()
	}
}
