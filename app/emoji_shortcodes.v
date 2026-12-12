// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import x.json2

// Discord-style :name: shortcodes for standard emoji (":see_no_evil:" -> 🙈).
// app/emoji_shortcodes.json is a copy of volt.im's static/emoji_shortcodes.json
// (scripts/sync-server-files.sh). It is decoded on first use. Android loads it
// from an APK asset; other platforms embed it.
__global emoji_shortcode_map = map[string]string{}
__global emoji_shortcodes_loaded = false

fn emoji_for_shortcode(name string) ?string {
	if !emoji_shortcodes_loaded {
		emoji_shortcodes_loaded = true
		emoji_shortcode_map = json2.decode[map[string]string](emoji_shortcodes_json()) or {
			eprintln('could not decode emoji shortcodes: ${err}')
			map[string]string{}
		}
	}
	return emoji_shortcode_map[name] or { return none }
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
