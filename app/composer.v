// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import math
import ui

const composer_text_inset = 8.0
const composer_scroll_gutter = 12.0
const composer_font_size = 15.0
const composer_line_height = 22.0
const composer_max_rows = 5

struct ComposerLayout {
	text        string
	width       f64
	height      f64
	caret       int
	focused     bool
	reveal      bool
	exact       bool
	font_family string
	rows        []ComposerRow
}

struct ComposerRow {
	start int
	end   int
}

// Match the custom renderer's text-area wrapping so the grow limit and the
// caret use the same rows as the editor. Row positions count Unicode runes.
fn composer_rows(text []rune, width f64, text_style ui.TextStyle) []ComposerRow {
	return wrapped_text_rows(TextWidths{ text: text, style: text_style }, width)
}

struct TextWidths {
	text            []rune
	style           ui.TextStyle
	spans           []MessageSpan
	preserve_spaces bool
}

fn (t TextWidths) measure(from int, to int) f64 {
	if t.spans.len == 0 || from == to {
		return volt_measure_text_width(t.text[from..to].string(), t.style)
	}
	mut lo := 0
	mut hi := t.spans.len
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if t.spans[mid].end <= from {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	mut segment_start := from
	mut width := 0.0
	for span in t.spans[lo..] {
		if span.start >= to {
			break
		}
		span_start := math.max(from, span.start)
		span_end := math.min(to, span.end)
		width += volt_measure_text_width(t.text[segment_start..span_start].string(), t.style)
		width += if span.emote != '' {
			span.size
		} else {
			volt_measure_text_width(t.text[span_start..span_end].string(), message_text_style(t.style,
				span.format))
		}
		segment_start = span_end
	}
	return width + volt_measure_text_width(t.text[segment_start..to].string(), t.style)
}

fn wrapped_text_rows(widths TextWidths, width f64) []ComposerRow {
	text := widths.text
	mut rows := []ComposerRow{}
	mut paragraph_start := 0
	for i, r in text {
		if r == `\n` || r == `\r` {
			if r == `\n` && i > 0 && text[i - 1] == `\r` {
				paragraph_start = i + 1
				continue
			}
			wrap_composer_paragraph(mut rows, widths, paragraph_start, i, width)
			paragraph_start = i + 1
		}
	}
	wrap_composer_paragraph(mut rows, widths, paragraph_start, text.len, width)
	return rows
}

fn wrap_composer_paragraph(mut rows []ComposerRow, widths TextWidths, from int, to int, width f64) {
	text := widths.text
	mut row_start := from
	for {
		// Find the edge of this row without measuring the rest of a long paragraph.
		mut probe := math.min(row_start + 32, to)
		mut fitted := row_start
		for widths.measure(row_start, probe) <= width {
			if probe == to {
				rows << ComposerRow{row_start, to}
				return
			}
			fitted = probe
			probe = math.min(row_start + 2 * (probe - row_start), to)
		}
		mut low := math.max(row_start + 1, fitted)
		mut high := probe - 1
		for low < high {
			mid := (low + high + 1) / 2
			if widths.measure(row_start, mid) <= width {
				low = mid
			} else {
				high = mid - 1
			}
		}
		mut end := low
		mut next := end
		if end < to && !widths.preserve_spaces {
			mut space := end
			for space > row_start && text[space] !in [` `, `\t`] {
				space--
			}
			if space > row_start {
				end = space
				next = space + 1
				for next < to && text[next] in [` `, `\t`] {
					next++
				}
			}
		}
		rows << ComposerRow{row_start, end}
		if next >= to {
			return
		}
		row_start = next
	}
}

fn chat_composer(mut a App, placeholder string, x f64, width f64, available_height f64) (ui.Element, f64) {
	text_style := style(theme().text, composer_font_size, false)
	background := ui.BoxStyle{ transparent: true }
	$if android {
		value := if a.composer_seed != '' { a.composer_seed } else { volt_text('composer') }
		previous := a.composer_layout
		rows := if value == previous.text && width == previous.width
			&& text_style.font_family == previous.font_family && previous.rows.len > 0 {
			previous.rows
		} else {
			composer_rows(value.runes(), math.max(1.0, width - 2 * composer_text_inset), text_style)
		}
		content_height := f64(rows.len) * composer_line_height + 2 * composer_text_inset
		max_height := math.min(available_height, composer_max_rows * composer_line_height + 2 * composer_text_inset)
		height := math.max(composer_button_h, math.min(content_height, max_height))
		a.composer_layout = ComposerLayout{
			text:        value
			width:       width
			rows:        rows
			height:      height
			font_family: text_style.font_family
		}
		return ui.Element{
			...ui.text_area('composer', '', ui.rect(x, composer_pad, width, height), background,
				text_style)
			placeholder:  placeholder
			padding_left: composer_text_inset
		}, height
	} $else $if macos && ui_custom_rendering ? {
		return multiline_composer(mut a, placeholder, x, width, available_height, text_style)
	} $else {
		return ui.Element{
			...ui.text_field_with_change_and_submit('composer', 'send', placeholder, '', ui.rect(x,
				composer_pad, width, composer_button_h), background, text_style, ui.keyboard_default)
			action_id: 'composer_changed'
		}, composer_button_h
	}
}

$if !android {
	fn multiline_composer(mut a App, placeholder string, x f64, width f64, available_height f64, text_style ui.TextStyle) (ui.Element, f64) {
		value := volt_text('composer')
		previous := a.composer_layout
		exact := volt_text_measurement_exact()
		text_width := math.max(1.0, width - composer_text_inset - composer_scroll_gutter)
		rows := if value == previous.text && width == previous.width && exact == previous.exact
			&& text_style.font_family == previous.font_family && previous.rows.len > 0 {
			previous.rows
		} else {
			composer_rows(value.runes(), text_width, text_style)
		}
		content_height := f64(rows.len) * composer_line_height + 2 * composer_text_inset
		max_height := math.min(available_height, composer_max_rows * composer_line_height + 2 * composer_text_inset)
		height := math.max(composer_button_h, math.min(content_height, max_height))
		focused := ui.focused_id() == 'composer'
		caret := ui.code_editor_selection_from_native(value, ui.text_area_caret('composer'),
			0).caret
		mut row_index := 0
		for i, row in rows {
			if row.start > caret {
				break
			}
			row_index = i
		}
		row_y := f64(row_index) * composer_line_height
		mut offset := math.min(volt_scroll_offset('composer'), math.max(0.0, content_height - height))
		changed := value != previous.text || caret != previous.caret || width != previous.width
			|| height != previous.height || focused != previous.focused || exact != previous.exact
			|| text_style.font_family != previous.font_family
		mut reveal := false
		if focused && (changed || previous.reveal) {
			visible_height := height - 2 * composer_text_inset
			target := math.clamp(offset, math.max(0.0, row_y + composer_line_height - visible_height),
				row_y)
			if target != offset {
				volt_scroll_to_offset('composer', target)
				offset = volt_scroll_offset('composer')
				// When the text grew, the old scroll range can clamp the request.
				reveal = changed && offset != target
				if reveal {
					volt_after(0, fn () {})
				}
			}
		}
		a.composer_layout = ComposerLayout{
			text:        value
			width:       width
			height:      height
			caret:       caret
			focused:     focused
			reveal:      reveal
			exact:       exact
			font_family: text_style.font_family
			rows:        rows
		}
		mut children := [
			ui.Element{
				...ui.text_area('composer', '', ui.rect(0, 0, width, height),
					ui.BoxStyle{ transparent: true }, text_style)
				padding_left:        composer_text_inset
				accessibility_label: placeholder
				action_id:           'composer_changed'
				emit_change:         true
			},
		]
		if value == '' && !focused {
			children << label(placeholder, ui.rect(composer_text_inset, composer_text_inset,
				text_width, composer_line_height), style(theme().dim, composer_font_size, false))
		}
		// The custom renderer draws selections in its text area. Draw the collapsed
		// insertion point over it, using the wrapped row and live scroll offset.
		if focused && ui.text_area_selection_length('composer') == 0 {
			row := rows[row_index]
			prefix := value.runes()[row.start..math.min(caret, row.end)].string()
			caret_x := composer_text_inset + math.min(volt_measure_text_width(prefix,
				text_style), text_width - 1)
			y := composer_text_inset + row_y - offset + 2
			top := math.max(y, composer_text_inset)
			bottom := math.min(y + composer_line_height - 4, height - composer_text_inset)
			if bottom > top {
				children << ui.view('', ui.rect(caret_x, top, 2, bottom - top), box(theme().text, 0), [])
			}
		}
		return ui.view('', ui.rect(x, composer_pad, width, height), ui.BoxStyle{
			transparent: true
		}, children), height
	}
}
