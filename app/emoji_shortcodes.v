// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

// Discord-style :name: shortcodes for standard emoji (":see_no_evil:" -> 🙈).
// app/emoji_shortcodes.txt is a copy of volt.im's static/emoji_shortcodes.txt
// (scripts/sync-server-files.sh): each line is an emoji followed by its names.
// It is parsed on first use. Android loads it from an APK asset; other
// platforms embed it.
__global emoji_shortcode_map = map[string]string{}
__global emoji_shortcodes_loaded = false

fn emoji_for_shortcode(name string) ?string {
	if !emoji_shortcodes_loaded {
		emoji_shortcodes_loaded = true
		for line in emoji_shortcodes_text().split_into_lines() {
			fields := line.split(' ')
			for alias in fields[1..] {
				emoji_shortcode_map[alias] = fields[0]
			}
		}
	}
	if emoji := emoji_shortcode_map[name] {
		return emoji
	}
	// name_tone1 to name_tone5 put a skin tone modifier after the base emoji's
	// first code point, as the web client does.
	tone := name.len - 6
	if tone > 0 && name[tone..tone + 5] == '_tone' && name[name.len - 1] >= `1`
		&& name[name.len - 1] <= `5` {
		base := emoji_shortcode_map[name[..tone]] or { return none }
		mut runes := base.runes()
		if runes.len > 1 && runes[1] == `\ufe0f` {
			runes.delete(1)
		}
		runes.insert(1, rune(0x1f3fa + int(name[name.len - 1] - `0`)))
		return runes.string()
	}
	return none
}

// The emoji for the shortcode name at text[start], unless the shortcode is
// part of a word, like the web client.
fn shortcode_emoji(text []rune, start int, name string) ?string {
	if start > 0 {
		r := text[start - 1]
		if (r >= `a` && r <= `z`) || (r >= `A` && r <= `Z`) || (r >= `0` && r <= `9`) || r in [
			`_`,
			`/`,
		] {
			return none
		}
	}
	return emoji_for_shortcode(name)
}
