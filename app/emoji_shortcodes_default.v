// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

fn emoji_shortcodes_json() string {
	return $embed_file('emoji_shortcodes.json').to_string()
}
