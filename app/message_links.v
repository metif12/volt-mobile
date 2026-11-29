module main

import encoding.utf8
import math
import net.urllib
import ui2

struct MessageLink {
	start int // Rune offsets, also used by the text wrapper.
	end   int
	url   string
}

struct MessageSpan {
	start int
	end   int
	url   string
	emote string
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
	text   string
	spans  []MessageLineSpan
	width  f64
	height f64 = line_h
}

const https_prefix = 'https://'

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

fn wrap_message_text(text string, text_style ui2.TextStyle, width f64, allow_links bool, emotes map[string]bool) []MessageLine {
	if (allow_links && text.contains('://')) || (emotes.len > 0 && text.contains(':'))
		|| text.contains('<s:') {
		runes, spans := message_spans(text.runes(), allow_links, emotes, width)
		if spans.len > 0 {
			return wrap_message_spans(runes, spans, text_style, width)
		}
		// Stickers from deleted packs became their shortcodes.
		return wrap_plain_message_text(runes.string(), text_style, width)
	}
	return wrap_plain_message_text(text, text_style, width)
}

fn wrap_plain_message_text(text string, text_style ui2.TextStyle, width f64) []MessageLine {
	return volt_wrap_text_to_width(text, text_style, width).map(MessageLine{
		text:  it
		width: volt_measure_text_width(it, text_style)
	})
}

fn wrap_message_spans(runes []rune, spans []MessageSpan, text_style ui2.TextStyle, width f64) []MessageLine {
	mut inline := map[int]f64{}
	for span in spans {
		if span.emote != '' {
			inline[span.start] = span.size
		}
	}
	widths := TextWidths{
		text:   runes
		style:  text_style
		inline: inline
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

fn message_line_elements(line MessageLine, key string, frame ui2.Rect, text_style ui2.TextStyle) []ui2.Element {
	if line.spans.len == 0 {
		return [label(line.text, frame, text_style)]
	}
	link_style := ui2.TextStyle{
		...text_style
		color:     c_accent_text
		underline: true
	}
	runes := line.text.runes()
	mut elements := []ui2.Element{}
	mut offset := 0
	mut x := 0.0
	for i, span in line.spans {
		if span.start > offset {
			elements << label(runes[offset..span.start].string(), ui2.rect(frame.x + x, frame.y,
				math.ceil(span.x - x) + 1, frame.height), text_style)
		}
		span_x := frame.x + span.x
		if span.sticker > 0 {
			elements << message_sticker_element('message_sticker:${key}:${i}', span.sticker,
				span.emote, ui2.rect(span_x,
					frame.y + (frame.height - span.size) / 2, span.size, span.size))
		} else if span.emote != '' {
			elements << ui2.Element{
				...ui2.image('', 'asset:emotes/${span.emote}.webp', ui2.rect(span_x,
					frame.y + (frame.height - span.size) / 2, span.size, span.size))
				accessibility_label: ':${span.emote}:'
			}
		} else {
			link_w := math.min(frame.width - span.x, math.ceil(span.end_x - span.x) + 1)
			link_text := runes[span.start..span.end].string()
			elements << ui2.Element{
				...ui2.button_view('message_link:${key}:${i}', ui2.rect(span_x,
					frame.y, link_w, frame.height), ui2.BoxStyle{ transparent: true }, [
					label(link_text, ui2.rect(0, 0, link_w, frame.height), link_style),
				])
				action_id:           'open_message_link:${span.url}'
				accessibility_role:  'link'
				accessibility_label: span.url
			}
		}
		x = span.end_x
		offset = span.end
	}
	if offset < runes.len {
		elements << label(runes[offset..].string(), ui2.rect(frame.x + x, frame.y,
			frame.width - x, frame.height), text_style)
	}
	return elements
}
