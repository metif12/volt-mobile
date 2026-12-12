// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import encoding.utf8
import math
import net.urllib
import ui

struct MessageLink {
	start int // Rune offsets, also used by the text wrapper.
	end   int
	url   string
}

struct MessageSpan {
	start  int
	end    int
	url    string
	emote  string
	format u8
	color  u32
	// A pack sticker's id; emote then holds its shortcode.
	sticker int
	size    f64
}

struct MessageLineSpan {
	MessageSpan
	x     f64
	end_x f64
}

struct MessageLine {
	text              string
	spans             []MessageLineSpan
	width             f64
	height            f64 = line_h
	quoted            bool
	code_block        bool
	code_block_height f64
}

const https_prefix = 'https://'
const message_quote_indent = 11.0

fn valid_message_link(url string) bool {
	parsed := urllib.parse(url) or { return false }
	return parsed.scheme == 'https' && parsed.hostname() != ''
}

fn message_links(text []rune) []MessageLink {
	mut links := []MessageLink{}
	mut i := 0
	for i + https_prefix.len < text.len {
		if text[i] !in [`h`, `H`] || (i > 0 && !utf8.is_space(text[i - 1])
			&& text[i - 1] !in [`(`, `[`, `{`, `<`, `"`, `'`, `\``])
			|| text[i..i + https_prefix.len].string().to_lower() != https_prefix {
			i++
			continue
		}
		mut end := i + https_prefix.len
		for end < text.len && !utf8.is_space(text[end]) && text[end] !in [`<`, `>`, `"`, `\``,
			`\\`] {
			end++
		}
		url := trim_message_link(text[i..end].string())
		if valid_message_link(url) {
			links << MessageLink{i, i + url.runes().len, https_prefix + url[https_prefix.len..]}
		}
		i = end
	}
	return links
}

fn trim_message_link(url string) string {
	mut end := url.len
	for end > https_prefix.len {
		last := url[end - 1]
		if last in [`.`, `,`, `!`, `?`, `;`, `:`, `'`] {
			end--
			continue
		}
		open := match last {
			`)` { '(' }
			`]` { '[' }
			`}` { '{' }
			else { break }
		}
		if url[..end].count(open) >= url[..end].count(last.ascii_str()) {
			break
		}
		end--
	}
	return url[..end]
}

fn wrap_message_text(text string, text_style ui.TextStyle, width f64, allow_links bool, emotes map[string]bool) []MessageLine {
	if !text.contains('> ') {
		return wrap_message_content(text, text_style, width, allow_links, emotes, true)
	}
	runes := text.replace('\r\n', '\n').replace('\r', '\n').runes()
	codes := if `\`` in runes { message_code_ranges(runes) } else { []MessageCodeRange{} }
	mut lines := []MessageLine{}
	mut block := []string{}
	mut quoted := false
	mut quote_rest := false
	mut code_end := 0
	mut next_code := 0
	for line_start := 0; line_start <= runes.len; {
		mut line_end := line_start
		for line_end < runes.len && runes[line_end] != `\n` {
			line_end++
		}
		line := runes[line_start..line_end].string()
		mut prefix := 0
		if !quote_rest && line_start >= code_end {
			if line.starts_with('>>> ') {
				prefix = 4
				quote_rest = true
			} else if line.starts_with('> ') {
				prefix = 2
			}
		}
		line_quoted := quote_rest || prefix > 0 || (quoted && line_start < code_end)
		if line_quoted != quoted && block.len > 0 {
			lines << wrap_message_block(block.join('\n'), text_style, width, allow_links, emotes, quoted)
			block.clear()
		}
		quoted = line_quoted
		block << line[prefix..]
		for next_code < codes.len && codes[next_code].start < line_end {
			code_end = codes[next_code].end
			next_code++
		}
		line_start = line_end + 1
	}
	lines << wrap_message_block(block.join('\n'), text_style, width, allow_links, emotes, quoted)
	return lines
}

fn wrap_message_block(text string, text_style ui.TextStyle, width f64, allow_links bool, emotes map[string]bool, quoted bool) []MessageLine {
	indent := if quoted { message_quote_indent } else { 0.0 }
	lines := wrap_message_content(text, text_style, math.max(1.0, width - indent), allow_links,
		emotes, false)
	if !quoted {
		return lines
	}
	return lines.map(MessageLine{ ...it, quoted: true, width: it.width + indent })
}

fn wrap_message_content(text string, text_style ui.TextStyle, width f64, allow_links bool, emotes map[string]bool, standalone bool) []MessageLine {
	if !text.contains('`') {
		return wrap_message_inline(text, text_style, width, allow_links, emotes, standalone)
	}
	normalized := text.replace('\r\n', '\n').replace('\r', '\n')
	runes := normalized.runes()
	mut lines := []MessageLine{}
	mut prose_start := 0
	for code in message_code_ranges(runes) {
		if !code.block {
			continue
		}
		if prose_start < code.start {
			prose_end := if runes[code.start - 1] == `\n` { code.start - 1 } else { code.start }
			before := runes[prose_start..prose_end].string()
			lines << wrap_message_inline(before, text_style, width, allow_links, emotes, false)
		}
		lines << wrap_message_code_block(runes[code.body_start..code.body_end], text_style, width)
		prose_start = code.end
		if prose_start < runes.len && runes[prose_start] == `\n` {
			prose_start++
		}
	}
	if prose_start == 0 {
		return wrap_message_inline(normalized, text_style, width, allow_links, emotes, standalone)
	}
	if prose_start < runes.len {
		lines << wrap_message_inline(runes[prose_start..].string(), text_style, width, allow_links, emotes,
			false)
	}
	return lines
}

fn wrap_message_inline(text string, text_style ui.TextStyle, width f64, allow_links bool, emotes map[string]bool, standalone bool) []MessageLine {
	has_emphasis := text.contains('*') || text.contains('~~')
	if (allow_links && text.contains('://')) || (emotes.len > 0 && text.contains(':'))
		|| text.contains('<s:') || has_emphasis || text.contains('`') {
		plain, formats := if has_emphasis {
			message_emphasis(text.runes())
		} else {
			text.runes(), []u8{}
		}
		runes, spans := message_spans(plain, formats, allow_links, emotes, width, standalone && formats.len == 0)
		if spans.len > 0 {
			return wrap_message_spans(runes, spans, text_style, width, false)
		}
		// Stickers from deleted packs became their shortcodes.
		return wrap_plain_message_text(runes.string(), text_style, width)
	}
	return wrap_plain_message_text(text, text_style, width)
}

fn wrap_plain_message_text(text string, text_style ui.TextStyle, width f64) []MessageLine {
	return volt_wrap_text_to_width(text, text_style, width).map(MessageLine{
		text:  it
		width: volt_measure_text_width(it, text_style)
	})
}

fn wrap_message_spans(runes []rune, spans []MessageSpan, text_style ui.TextStyle, width f64, preserve_spaces bool) []MessageLine {
	widths := TextWidths{
		text:            runes
		style:           text_style
		spans:           spans.filter(it.emote != '' || it.format != 0)
		preserve_spaces: preserve_spaces
	}
	mut lines := []MessageLine{}
	mut next_span := 0
	for row in wrapped_text_rows(widths, width) {
		mut fragments := []MessageLineSpan{}
		mut height := line_h
		for next_span < spans.len && spans[next_span].start < row.end {
			span := spans[next_span]
			fragment_start := math.max(row.start, span.start)
			fragment_end := math.min(row.end, span.end)
			if fragment_start < fragment_end {
				fragments << MessageLineSpan{
					MessageSpan: MessageSpan{
						...span
						start: fragment_start - row.start
						end:   fragment_end - row.start
					}
					x:           widths.measure(row.start, fragment_start)
					end_x:       widths.measure(row.start, fragment_end)
				}
				height = math.max(height, span.size)
			}
			if span.end > row.end {
				break
			}
			next_span++
		}
		lines << MessageLine{
			text:   runes[row.start..row.end].string()
			spans:  fragments
			width:  widths.measure(row.start, row.end)
			height: height
		}
	}
	return lines
}

fn message_line_elements(line MessageLine, key string, frame ui.Rect, text_style ui.TextStyle) []ui.Element {
	if line.spans.len == 0 {
		return [label(line.text, frame, text_style)]
	}
	link_style := ui.TextStyle{
		...text_style
		color:     c_accent_text
		underline: true
	}
	runes := line.text.runes()
	mut elements := []ui.Element{}
	mut offset := 0
	mut x := 0.0
	for i, span in line.spans {
		if span.start > offset {
			elements << label(runes[offset..span.start].string(), ui.rect(frame.x + x, frame.y,
				math.ceil(span.x - x) + 1, frame.height), text_style)
		}
		span_x := frame.x + span.x
		if span.sticker > 0 {
			elements << message_sticker_element('message_sticker:${key}:${i}', span.sticker,
				span.emote, ui.rect(span_x,
					frame.y + (frame.height - span.size) / 2, span.size, span.size))
		} else if span.emote != '' {
			elements << ui.Element{
				...ui.image('', 'asset:emotes/${span.emote}.webp', ui.rect(span_x,
					frame.y + (frame.height - span.size) / 2, span.size, span.size))
				accessibility_label: ':${span.emote}:'
			}
		} else {
			span_width := math.min(frame.width - span.x, math.ceil(span.end_x - span.x) + 1)
			span_text := runes[span.start..span.end].string()
			if span.url == '' {
				span_style := if span.color != 0 {
					ui.TextStyle{ ...text_style, color: span.color }
				} else {
					message_text_style(text_style, span.format)
				}
				span_frame := ui.rect(span_x, frame.y, span_width, frame.height)
				if span.format & message_code != 0 {
					elements << ui.view('', span_frame, box(c_panel, 3), [
						label(span_text, ui.rect(0, 0, span_width, frame.height), span_style),
					])
				} else {
					elements << label(span_text, span_frame, span_style)
				}
			} else {
				elements << ui.Element{
					...ui.button_view('message_link:${key}:${i}', ui.rect(span_x,
						frame.y, span_width, frame.height), ui.BoxStyle{ transparent: true }, [
						label(span_text, ui.rect(0, 0, span_width, frame.height),
							message_text_style(link_style, span.format)),
					])
					action_id:           'open_message_link:${span.url}'
					accessibility_role:  'link'
					accessibility_label: span.url
				}
			}
		}
		x = span.end_x
		offset = span.end
	}
	if offset < runes.len {
		elements << label(runes[offset..].string(), ui.rect(frame.x + x, frame.y,
			frame.width - x, frame.height), text_style)
	}
	return elements
}
