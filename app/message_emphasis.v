// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import encoding.utf8
import ui

const message_italic = u8(1)
const message_bold = u8(2)
const message_strike = u8(4)

struct MessageDelimiter {
	start  int
	length int
	format u8
}

struct MessageFormatChange {
	length int
	format u8
	closes int
}

fn message_emphasis(text []rune) ([]rune, []u8) {
	mut open := []MessageDelimiter{}
	mut changes := map[int]MessageFormatChange{}
	codes := if `\`` in text { message_code_ranges(text) } else { []MessageCodeRange{} }
	mut next_code := 0
	mut url_end := 0
	for i := 0; i < text.len; {
		if next_code < codes.len && codes[next_code].start == i {
			i = codes[next_code].end
			next_code++
			continue
		}
		match text[i] {
			`\n`, `\r` {
				open.clear()
				i++
			}
			`*`, `~` {
				mut end := i + 1
				for end < text.len && text[end] == text[i] {
					end++
				}
				pair_message_delimiter(text, i, end, i < url_end, mut open, mut changes)
				i = end
			}
			`h`, `H` {
				url_end = message_emphasis_url_end(text, i)
				if url_end == 0 {
					i++
					continue
				}
				mut tail := url_end
				for tail > i && text[tail - 1] in [`*`, `~`] {
					tail--
				}
				i = tail
			}
			else {
				i++
			}
		}
	}
	if changes.len == 0 {
		return text, []u8{}
	}
	mut plain := []rune{cap: text.len}
	mut formats := []u8{cap: text.len}
	mut active := []u8{}
	mut format := u8(0)
	for i := 0; i < text.len; {
		if change := changes[i] {
			if change.closes > 0 {
				active.trim(active.len - change.closes)
			} else {
				active << change.format
			}
			format = 0
			for flags in active {
				format |= flags
			}
			i += change.length
			continue
		}
		plain << text[i]
		formats << format
		i++
	}
	return plain, formats
}

fn pair_message_delimiter(text []rune, start int, end int, in_url bool, mut open []MessageDelimiter, mut changes map[int]MessageFormatChange) {
	length := end - start
	format := if text[start] == `*` && length <= 3 {
		u8(length)
	} else if text[start] == `~` && length == 2 {
		message_strike
	} else {
		return
	}
	if start > 0 && text[start - 1] == `\\` {
		return
	}
	mut opener_index := -1
	for i, opener in open {
		if opener.format == format {
			opener_index = i
			break
		}
	}
	can_close := start > 0 && !utf8.is_space(text[start - 1])
	if can_close && opener_index >= 0 {
		changes[open[opener_index].start] = MessageFormatChange{length, format, 0}
		changes[start] = MessageFormatChange{length, 0, 1}
		open.trim(opener_index)
	} else if can_close && format == (message_bold | message_italic) && open.len >= 2
		&& (open[open.len - 2].format | open.last().format) == format {
		for opener in open[open.len - 2..] {
			changes[opener.start] = MessageFormatChange{opener.length, opener.format, 0}
		}
		changes[start] = MessageFormatChange{length, 0, 2}
		open.trim(open.len - 2)
	} else if !in_url && end < text.len && !utf8.is_space(text[end]) {
		if opener_index >= 0 {
			open.trim(opener_index)
		}
		open << MessageDelimiter{start, length, format}
	}
}

// Skip the URL body. Delimiters at its end can still close surrounding formatting.
fn message_emphasis_url_end(text []rune, start int) int {
	if start + 8 >= text.len {
		return 0
	}
	prefix := text[start..start + 8].string().to_lower()
	if !prefix.starts_with('http://') && prefix != 'https://' {
		return 0
	}
	mut end := start + 7
	for end < text.len && !utf8.is_space(text[end]) && text[end] !in [`<`, `>`, `\"`, `\``, `\\`] {
		end++
	}
	for end > start + 7 && text[end - 1] in [`.`, `,`, `!`, `?`, `;`, `:`, `'`, `)`, `]`, `}`] {
		end--
	}
	return end
}

fn message_text_style(base ui.TextStyle, format u8) ui.TextStyle {
	bold := base.bold || format & message_bold != 0
	return ui.TextStyle{
		...base
		bold:          bold
		italic:        base.italic || format & message_italic != 0
		strikethrough: base.strikethrough || format & message_strike != 0
		font_family:   if format & message_code != 0 {
			interface_font_family('monospace', bold)
		} else if bold != base.bold {
			interface_font_family(app().appearance.saved.interface_font, bold)
		} else {
			base.font_family
		}
	}
}
