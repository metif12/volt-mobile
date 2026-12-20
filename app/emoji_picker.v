// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import math
import ui

// The emoji tab of the sticker panel, like Telegram's emoji selector.

const emoji_panel_h = 300.0
const panel_tabs_h = 34.0
const emoji_search_h = 40.0
const emoji_categories_h = 32.0
const emoji_cell = 44.0

enum PanelTab {
	stickers
	emoji
}

struct EmojiEntry {
	glyph    string
	names    []string
	category int
}

// The category strip's icons, in order: All first.
const emoji_category_icons = ['·', '😀', '👤', '🐶', '🍔', '✈', '⚽', '💡', '❤', '🏳']
const emoji_category_names = ['Smileys', 'People', 'Animals', 'Food', 'Travel', 'Activities',
	'Objects', 'Symbols', 'Flags']

__global emoji_entries_cache = []EmojiEntry{}
__global emoji_entries_loaded = false

// emoji_entries parses the bundled shortcode map once: one entry per emoji
// with all of its names, for the grid and its search.
fn emoji_entries() []EmojiEntry {
	if emoji_entries_loaded {
		return emoji_entries_cache
	}
	emoji_entries_loaded = true
	mut entries := []EmojiEntry{}
	mut seen := map[string]bool{}
	for line in emoji_shortcodes_text().split_into_lines() {
		fields := line.split(' ')
		if fields.len < 2 || fields[0] == '' || seen[fields[0]] {
			continue
		}
		seen[fields[0]] = true
		entries << EmojiEntry{
			glyph:    fields[0]
			names:    fields[1..]
			category: emoji_category(fields[0])
		}
	}
	emoji_entries_cache = entries.clone()
	return entries
}

fn emoji_available() bool {
	return emoji_shortcodes_text().len > 0
}

// emoji_category groups an emoji by the block of its first code point. The
// borders are approximate; they only drive the category strip.
fn emoji_category(glyph string) int {
	runes := glyph.runes()
	if runes.len == 0 {
		return 7
	}
	r := runes[0]
	if r >= 0x1F1E6 && r <= 0x1F1FF {
		return 8
	}
	if (r >= 0x1F466 && r <= 0x1F487) || (r >= 0x1F930 && r <= 0x1F9FF) || (r >= 0x1FA70 && r <= 0x1FAFF) {
		return 1
	}
	if r >= 0x1F600 && r <= 0x1F64F {
		return 0
	}
	if r >= 0x1F400 && r <= 0x1F43E {
		return 2
	}
	if r >= 0x1F330 && r <= 0x1F37F {
		return 3
	}
	if (r >= 0x1F680 && r <= 0x1F6FF) || (r >= 0x1F30D && r <= 0x1F32C) {
		return 4
	}
	if (r >= 0x1F380 && r <= 0x1F3FA) || r == 0x26BD || r == 0x26BE {
		return 5
	}
	if r >= 0x1F4A0 && r <= 0x1F5D9 {
		return 6
	}
	return 7
}

// emoji_matches filters the grid by the search text and the category, with
// -1 for All.
fn emoji_matches(entry EmojiEntry, query string, category int) bool {
	if category >= 0 && entry.category != category {
		return false
	}
	if query == '' {
		return true
	}
	for name in entry.names {
		if name.contains(query) {
			return true
		}
	}
	return false
}

fn filtered_emoji(query string, category int) []EmojiEntry {
	text := query.to_lower().replace(' ', '_')
	return emoji_entries().filter(emoji_matches(it, text, category))
}

// splice_emoji inserts the glyph at the caret, or at the end when the
// composer is not focused. The caret counts runes.
fn splice_emoji(text string, caret int, glyph string, at_caret bool) string {
	mut runes := text.runes()
	mut pos := if at_caret && caret >= 0 && caret <= runes.len { caret } else { runes.len }
	for r in glyph.runes() {
		runes.insert(pos, r)
		pos++
	}
	return runes.string()
}

fn insert_emoji(mut a App, glyph string) {
	focused := ui.focused_id() == 'composer'
	value := splice_emoji(volt_text('composer'), ui.text_area_caret('composer'), glyph, focused)
	volt_set_text('composer', value)
	remember_composer_draft(mut a, value)
	composer_typing_changed(mut a)
	a.emoji_recent = recent_emoji(a.emoji_recent, glyph)
}

// recent_emoji moves the glyph to the front of the recent list.
fn recent_emoji(recent []string, glyph string) []string {
	mut out := [glyph]
	for item in recent {
		if item != glyph && out.len < 16 {
			out << item
		}
	}
	return out
}

fn panel_tab_button(id string, title string, frame ui.Rect, active bool) ui.Element {
	return ui.Element{
		...ui.button(id, title, frame, ui.BoxStyle{ transparent: true, radius: 8 }, centered(if active {
			theme().accent
		} else {
			theme().dim
		}, 13, active))
		accessibility_label: title
	}
}

// emoji_picker is the emoji tab: search, the category strip and the grid.
fn emoji_picker(a App, frame ui.Rect) ui.Element {
	entries := filtered_emoji(a.emoji_search, a.emoji_category)
	mut children := []ui.Element{}
	focused := ui.focused_id() == 'emoji_search'
	children << ui.Element{
		...ui.text_area('emoji_search', '', ui.rect(8, 4, frame.width - 16, 30), box(theme().input,
			8), style(theme().text, 14, false))
		action_id:           'emoji_search_changed'
		emit_change:         true
		accessibility_label: tr('Search emoji')
	}
	if a.emoji_search == '' && !focused {
		children << label(tr('Search emoji'), ui.rect(16, 10, frame.width - 32, 18), style(theme().dim,
			14, false))
	}
	category_w := frame.width / f64(emoji_category_icons.len)
	for i, icon in emoji_category_icons {
		active := a.emoji_category == i - 1
		children << ui.Element{
			...ui.button('emoji_category:${i - 1}', icon, ui.rect(f64(i) * category_w,
				emoji_search_h - 2, category_w, emoji_categories_h), ui.BoxStyle{ transparent: true,
				radius: 8 }, centered(if active {
				theme().accent
			} else {
				theme().dim
			}, 15, active))
			accessibility_label: if i == 0 { tr('All emoji') } else { tr(emoji_category_names[i - 1]) }
		}
	}
	mut cells := []ui.Element{}
	columns := math.max(1, int(frame.width / emoji_cell))
	cell_w := frame.width / columns
	mut y := 0.0
	mut shown := 0
	if a.emoji_search == '' && a.emoji_category < 0 && a.emoji_recent.len > 0 {
		for glyph in a.emoji_recent {
			x := f64(shown % columns) * cell_w
			cy := f64(shown / columns) * emoji_cell
			cells << emoji_cell_button(glyph, x, cy, cell_w)
			shown++
		}
		y = f64((shown + columns - 1) / columns) * emoji_cell
	}
	for entry in entries {
		if a.emoji_search == '' && a.emoji_category < 0 && entry.glyph in a.emoji_recent {
			continue
		}
		x := f64(shown % columns) * cell_w
		cy := y + f64(shown / columns) * emoji_cell
		cells << emoji_cell_button(entry.glyph, x, cy, cell_w)
		shown++
	}
	y += f64((shown + columns - 1) / columns) * emoji_cell
	cells << scroll_extent(y)
	grid_y := emoji_search_h + emoji_categories_h
	children << ui.Element{
		...ui.scroll('emoji_grid', ui.rect(0, grid_y, frame.width, frame.height - grid_y),
			theme().input, cells)
		box: ui.BoxStyle{ transparent: true }
	}
	return ui.view('emoji_tab', frame, ui.BoxStyle{ transparent: true }, children)
}

fn emoji_cell_button(glyph string, x f64, y f64, width f64) ui.Element {
	return ui.Element{
		...ui.button(glyph, glyph, ui.rect(x, y, width, emoji_cell), ui.BoxStyle{ transparent: true,
			radius: 9 }, centered(theme().text, 24, false))
		accessibility_label: glyph
	}
}

// panel_height is the sticker panel's height for the open tab.
fn panel_height(a &App) f64 {
	return if a.panel_tab == .emoji { emoji_panel_h } else { sticker_picker_h }
}
