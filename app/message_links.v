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

struct MessageLine {
	text  string
	links []MessageLink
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

fn wrap_message_text(text string, text_style ui2.TextStyle, width f64, allow_links bool) []MessageLine {
	if allow_links && text.contains('://') {
		runes := text.runes()
		links := message_links(runes)
		if links.len > 0 {
			mut lines := []MessageLine{}
			mut next_link := 0
			for row in composer_rows(runes, width, text_style) {
				mut fragments := []MessageLink{}
				for next_link < links.len && links[next_link].start < row.end {
					link := links[next_link]
					fragments << MessageLink{
						start: math.max(row.start, link.start) - row.start
						end:   math.min(row.end, link.end) - row.start
						url:   link.url
					}
					if link.end > row.end {
						break
					}
					next_link++
				}
				lines << MessageLine{runes[row.start..row.end].string(), fragments}
			}
			return lines
		}
	}
	return volt_wrap_text_to_width(text, text_style, width).map(MessageLine{ text: it })
}

fn message_line_elements(line MessageLine, key string, frame ui2.Rect, text_style ui2.TextStyle) []ui2.Element {
	if line.links.len == 0 {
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
	for i, link in line.links {
		prefix_w := volt_measure_text_width(runes[..link.start].string(), text_style)
		if link.start > offset {
			elements << label(runes[offset..link.start].string(), ui2.rect(frame.x + x, frame.y,
				math.ceil(prefix_w - x) + 1, frame.height), text_style)
		}
		x = volt_measure_text_width(runes[..link.end].string(), text_style)
		link_w := math.min(frame.width - prefix_w, math.ceil(x - prefix_w) + 1)
		link_text := runes[link.start..link.end].string()
		elements << ui2.Element{
			...ui2.button_view('message_link:${key}:${i}', ui2.rect(frame.x + prefix_w,
				frame.y, link_w, frame.height), ui2.BoxStyle{ transparent: true }, [
				label(link_text, ui2.rect(0, 0, link_w, frame.height), link_style),
			])
			action_id:           'open_message_link:${link.url}'
			accessibility_role:  'link'
			accessibility_label: link.url
		}
		offset = link.end
	}
	if offset < runes.len {
		elements << label(runes[offset..].string(), ui2.rect(frame.x + x, frame.y,
			frame.width - x, frame.height), text_style)
	}
	return elements
}
