module main

import math
import ui2

const composer_text_inset = 8.0
const composer_scroll_gutter = 12.0
const composer_font_size = 16.0
const composer_line_height = 20.0
const composer_max_rows = 5

struct ComposerLayout {
	text    string
	width   f64
	height  f64
	caret   int
	focused bool
	reveal  bool
	exact   bool
	rows    []ComposerRow
}

struct ComposerRow {
	start int
	end   int
}

// Match the custom renderer's text-area wrapping so the grow limit and the
// caret use the same rows as the editor. Row positions count Unicode runes.
fn composer_rows(text []rune, width f64, text_style ui2.TextStyle) []ComposerRow {
	mut rows := []ComposerRow{}
	mut paragraph_start := 0
	for i, r in text {
		if r == `\n` || r == `\r` {
			if r == `\n` && i > 0 && text[i - 1] == `\r` {
				paragraph_start = i + 1
				continue
			}
			wrap_composer_paragraph(mut rows, text, paragraph_start, i, width, text_style)
			paragraph_start = i + 1
		}
	}
	wrap_composer_paragraph(mut rows, text, paragraph_start, text.len, width, text_style)
	return rows
}

fn wrap_composer_paragraph(mut rows []ComposerRow, text []rune, from int, to int, width f64, text_style ui2.TextStyle) {
	mut row_start := from
	for {
		if volt_measure_text_width(text[row_start..to].string(), text_style) <= width {
			rows << ComposerRow{row_start, to}
			return
		}
		mut low := row_start + 1
		mut high := to
		for low < high {
			mid := (low + high + 1) / 2
			if volt_measure_text_width(text[row_start..mid].string(), text_style) <= width {
				low = mid
			} else {
				high = mid - 1
			}
		}
		mut end := low
		mut next := end
		if end < to {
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

fn chat_composer(mut a App, placeholder string, width f64, available_height f64) (ui2.Element, f64) {
	text_style := style(c_text, composer_font_size, false)
	$if android {
		value := volt_text('composer')
		previous := a.composer_layout
		rows := if value == previous.text && width == previous.width && previous.rows.len > 0 {
			previous.rows
		} else {
			composer_rows(value.runes(), math.max(1.0, width - 2 * composer_text_inset), text_style)
		}
		content_height := f64(rows.len) * composer_line_height + 2 * composer_text_inset
		max_height := math.min(available_height, composer_max_rows * composer_line_height + 2 * composer_text_inset)
		height := math.max(composer_button_h, math.min(content_height, max_height))
		a.composer_layout = ComposerLayout{ text: value, width: width, rows: rows, height: height }
		return ui2.Element{
			...ui2.text_area('composer', '', ui2.rect(10, composer_pad, width, height), field_box(), text_style)
			placeholder: placeholder
		}, height
	} $else $if macos && ui2_custom_rendering ? {
		return multiline_composer(mut a, placeholder, width, available_height, text_style)
	} $else {
		return ui2.text_field_with_submit('composer', 'send', placeholder, '', ui2.rect(10,
			composer_pad, width, composer_button_h), field_box(), text_style, ui2.keyboard_default), composer_button_h
	}
}

$if !android {
	fn multiline_composer(mut a App, placeholder string, width f64, available_height f64, text_style ui2.TextStyle) (ui2.Element, f64) {
		value := volt_text('composer')
		previous := a.composer_layout
		exact := volt_text_measurement_exact()
		text_width := math.max(1.0, width - composer_text_inset - composer_scroll_gutter)
		rows := if value == previous.text && width == previous.width && exact == previous.exact
			&& previous.rows.len > 0 {
			previous.rows
		} else {
			composer_rows(value.runes(), text_width, text_style)
		}
		content_height := f64(rows.len) * composer_line_height + 2 * composer_text_inset
		max_height := math.min(available_height, composer_max_rows * composer_line_height + 2 * composer_text_inset)
		height := math.max(composer_button_h, math.min(content_height, max_height))
		focused := ui2.focused_id() == 'composer'
		caret := ui2.code_editor_selection_from_native(value, ui2.text_area_caret('composer'),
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
			text:    value
			width:   width
			height:  height
			caret:   caret
			focused: focused
			reveal:  reveal
			exact:   exact
			rows:    rows
		}
		mut children := [
			ui2.Element{
				...ui2.text_area('composer', '', ui2.rect(0, 0, width, height), field_box(), text_style)
				padding_left:        composer_text_inset
				accessibility_label: placeholder
			},
		]
		if value == '' && !focused {
			children << label(placeholder, ui2.rect(composer_text_inset, composer_text_inset,
				text_width, composer_line_height), style(c_dim, composer_font_size, false))
		}
		// The custom renderer draws selections in its text area. Draw the collapsed
		// insertion point over it, using the wrapped row and live scroll offset.
		if focused && ui2.text_area_selection_length('composer') == 0 {
			row := rows[row_index]
			prefix := value.runes()[row.start..math.min(caret, row.end)].string()
			x := composer_text_inset + math.min(volt_measure_text_width(prefix, text_style), text_width - 1)
			y := composer_text_inset + row_y - offset + 2
			top := math.max(y, composer_text_inset)
			bottom := math.min(y + composer_line_height - 4, height - composer_text_inset)
			if bottom > top {
				children << ui2.view('', ui2.rect(x, top, 2, bottom - top), box(c_text, 0), [])
			}
		}
		return ui2.view('', ui2.rect(10, composer_pad, width, height), ui2.BoxStyle{
			transparent: true
		}, children), height
	}
}
