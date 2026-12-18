// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import math

const inline_emote_size = 22.0
const standalone_emote_size = 100.0

struct MessageSpanBuilder {
mut:
	runes       []rune
	spans       []MessageSpan
	plain_start int
	format      u8
}

fn (mut b MessageSpanBuilder) flush_text() {
	if b.format != 0 && b.plain_start < b.runes.len {
		b.spans << MessageSpan{ start: b.plain_start, end: b.runes.len, format: b.format }
	}
	b.plain_start = b.runes.len
}

fn (mut b MessageSpanBuilder) append_span(span MessageSpan, length int) {
	b.flush_text()
	b.plain_start += length
	b.spans << MessageSpan{ ...span, start: b.runes.len, end: b.plain_start, format: b.format | span.format }
}

fn message_spans(text []rune, formats []u8, allow_links bool, emotes map[string]bool, width f64, standalone bool) ([]rune, []MessageSpan) {
	links := if allow_links || emotes.len > 0 { message_links(text) } else { []MessageLink{} }
	codes := if `\`` in text { message_code_ranges(text) } else { []MessageCodeRange{} }
	mut body := MessageSpanBuilder{ runes: []rune{cap: text.len} }
	mut i := 0
	mut next_link := 0
	mut next_code := 0
	for i < text.len {
		if formats.len > 0 && body.format != formats[i] {
			body.flush_text()
			body.format = formats[i]
		}
		if next_code < codes.len && codes[next_code].start == i {
			code := codes[next_code]
			body.append_span(MessageSpan{ format: message_code }, code.body_end - code.body_start)
			body.runes << text[code.body_start..code.body_end]
			i = code.end
			next_code++
			for next_link < links.len && links[next_link].start < i {
				next_link++
			}
			continue
		}
		if next_link < links.len && i == links[next_link].start {
			link := links[next_link]
			if allow_links {
				body.append_span(MessageSpan{ url: link.url }, link.end - i)
			}
			body.runes << text[i..link.end]
			i = link.end
			next_link++
			continue
		}
		if text[i] == `<` {
			if token := message_sticker_token(text, i) {
				if sticker_image_missing(token.id) {
					// The pack was deleted: show the shortcode, as the web does.
					body.runes << ':${token.name}:'.runes()
				} else {
					limit := if standalone && i == 0 && token.end == text.len {
						standalone_emote_size
					} else {
						inline_emote_size
					}
					body.append_span(MessageSpan{
						emote:   token.name
						sticker: token.id
						size:    math.min(width, limit)
					}, 1)
					body.runes << `\uFFFC`
				}
				i = token.end
				continue
			}
		} else if text[i] == `:` {
			end := message_shortcode_end(text, i)
			if end > 0 {
				name := text[i + 1..end].string()
				if emotes[name] && !discord_emote_shortcode(text, i, end) {
					limit := if standalone && i == 0 && end + 1 == text.len {
						standalone_emote_size
					} else {
						inline_emote_size
					}
					body.append_span(MessageSpan{
						emote: name
						size:  math.min(width, limit)
					}, 1)
					// One rune reserves an indivisible slot for the image.
					body.runes << `\uFFFC`
				} else if emoji := shortcode_emoji(text, i, name) {
					body.runes << emoji.runes()
				} else {
					body.runes << text[i..end + 1]
				}
				i = end + 1
				continue
			}
		}
		body.runes << text[i]
		i++
	}
	body.flush_text()
	return body.runes, body.spans
}

fn message_emote_end(text []rune, start int) int {
	return message_name_end(text, start, false)
}

// Like message_emote_end, but also allows `+` for emoji names such as :+1:.
fn message_shortcode_end(text []rune, start int) int {
	return message_name_end(text, start, true)
}

fn message_name_end(text []rune, start int, allow_plus bool) int {
	mut i := start + 1
	for i < text.len {
		r := text[i]
		if !(r >= `a` && r <= `z`) && !(r >= `A` && r <= `Z`) && !(r >= `0` && r <= `9`)
			&& r !in [`_`, `-`] && !(allow_plus && r == `+`) {
			break
		}
		i++
	}
	if i > start + 1 && i < text.len && text[i] == `:` {
		return i
	}
	return 0
}

fn discord_emote_shortcode(text []rune, start int, end int) bool {
	if (start == 0 || text[start - 1] != `<`)
		&& (start < 2 || text[start - 2] != `<` || text[start - 1] != `a`) {
		return false
	}
	mut i := end + 1
	for i < text.len && text[i] >= `0` && text[i] <= `9` {
		i++
	}
	return i > end + 1 && i < text.len && text[i] == `>`
}
