module main

import math

const inline_emote_size = 22.0
const standalone_emote_size = 100.0

fn message_spans(text []rune, allow_links bool, emotes map[string]bool, width f64, standalone bool) ([]rune, []MessageSpan) {
	links := if allow_links || emotes.len > 0 { message_links(text) } else { []MessageLink{} }
	mut runes := []rune{cap: text.len}
	mut spans := []MessageSpan{}
	mut i := 0
	mut next_link := 0
	mut code_end := 0
	for i < text.len {
		if next_link < links.len && i == links[next_link].start {
			link := links[next_link]
			if allow_links {
				spans << MessageSpan{ start: runes.len, end: runes.len + link.end - i, url: link.url }
			}
			runes << text[i..link.end]
			i = link.end
			next_link++
			continue
		}
		if i >= code_end {
			if text[i] == `\`` {
				code_end = message_code_end(text, i)
			} else if text[i] == `<` {
				if token := message_sticker_token(text, i) {
					if sticker_image_missing(token.id) {
						// The pack was deleted: show the shortcode, as the web does.
						runes << ':${token.name}:'.runes()
					} else {
						limit := if standalone && i == 0 && token.end == text.len {
							standalone_emote_size
						} else {
							inline_emote_size
						}
						spans << MessageSpan{
							start:   runes.len
							end:     runes.len + 1
							emote:   token.name
							sticker: token.id
							size:    math.min(width, limit)
						}
						runes << `\uFFFC`
					}
					i = token.end
					continue
				}
			} else if emotes.len > 0 && text[i] == `:` {
				end := message_emote_end(text, i)
				if end > 0 {
					name := text[i + 1..end].string()
					if emotes[name] && !discord_emote_shortcode(text, i, end) {
						limit := if standalone && i == 0 && end + 1 == text.len {
							standalone_emote_size
						} else {
							inline_emote_size
						}
						spans << MessageSpan{
							start: runes.len
							end:   runes.len + 1
							emote: name
							size:  math.min(width, limit)
						}
						// One rune reserves an indivisible slot for the image.
						runes << `\uFFFC`
					} else {
						runes << text[i..end + 1]
					}
					i = end + 1
					continue
				}
			}
		}
		runes << text[i]
		i++
	}
	return runes, spans
}

fn message_emote_end(text []rune, start int) int {
	mut i := start + 1
	for i < text.len {
		r := text[i]
		if !(r >= `a` && r <= `z`) && !(r >= `A` && r <= `Z`) && !(r >= `0` && r <= `9`)
			&& r !in [`_`, `-`] {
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

fn message_code_end(text []rune, start int) int {
	mut fence := 1
	for start + fence < text.len && text[start + fence] == `\`` {
		fence++
	}
	mut i := start + fence
	for i < text.len {
		mut ticks := 0
		for i + ticks < text.len && text[i + ticks] == `\`` {
			ticks++
		}
		if ticks == fence {
			return i + ticks
		}
		i += math.max(1, ticks)
	}
	return start + fence
}
