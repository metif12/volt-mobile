module main

import math
import ui2

const sticker_cell = 72.0
const sticker_size = 56.0
const sticker_picker_h = 232.0

// The app ships the server's emote images, so a sticker is the same
// `:name:` message the web sends; alone in a message it renders large.
fn sticker_names(emotes map[string]bool) []string {
	mut names := emotes.keys()
	names.sort()
	return names
}

fn toggle_sticker_picker(mut a App) {
	a.sticker_picker = !a.sticker_picker && a.emotes.len > 0 && a.screen == .chat
	if a.sticker_picker {
		volt_dismiss_keyboard()
	}
}

fn send_sticker(mut a App, name string) {
	if !a.sticker_picker || !a.emotes[name] {
		return
	}
	a.sticker_picker = false
	send_text(mut a, ':${name}:')
}

fn sticker_picker(a App, frame ui2.Rect) ui2.Element {
	names := sticker_names(a.emotes)
	columns := math.max(1, int(frame.width / sticker_cell))
	cell_w := frame.width / columns
	mut cells := []ui2.Element{}
	for i, name in names {
		x := f64(i % columns) * cell_w
		y := f64(i / columns) * sticker_cell
		image := ui2.image('', 'asset:emotes/${name}.webp', ui2.rect((cell_w - sticker_size) / 2,
			(sticker_cell - sticker_size) / 2, sticker_size, sticker_size))
		cells << ui2.Element{
			...ui2.button_view('sticker:${name}', ui2.rect(x, y, cell_w, sticker_cell),
				ui2.BoxStyle{ transparent: true, radius: 9 }, [image])
			accessibility_label: name
		}
	}
	rows := (names.len + columns - 1) / columns
	cells << scroll_extent(f64(rows) * sticker_cell)
	return ui2.Element{
		...ui2.scroll('sticker_picker', frame, c_input, cells)
		box: field_box()
	}
}
