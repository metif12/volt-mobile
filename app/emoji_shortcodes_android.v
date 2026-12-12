// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

// The APK ships the shortcode map once as an asset instead of embedding it in
// each ABI's library. VActivity passes it to volt_ui_start.
__global android_emoji_shortcodes_json = ''

fn emoji_shortcodes_json() string {
	return android_emoji_shortcodes_json
}
