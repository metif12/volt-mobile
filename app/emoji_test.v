// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

fn test_emoji_entries_parse_and_dedupe() {
	entries := emoji_entries()
	assert entries.len > 1000
	assert entries.all(it.glyph != '' && it.names.len > 0)
	mut seen := map[string]bool{}
	for entry in entries {
		assert !seen[entry.glyph]
		seen[entry.glyph] = true
	}
}

fn test_emoji_search_matches_names() {
	assert filtered_emoji('thumbs_up', -1).any(it.glyph == '👍')
	thumbs := EmojiEntry{
		glyph:    '👍'
		names:    ['+1', 'thumbs_up']
		category: 6
	}
	assert emoji_matches(thumbs, '', -1)
	assert emoji_matches(thumbs, 'thumb', -1)
	assert emoji_matches(thumbs, 'thumb', 6)
	assert !emoji_matches(thumbs, 'thumb', 0)
	assert !emoji_matches(thumbs, 'dog', -1)
}

fn test_emoji_category_by_code_point() {
	assert emoji_category('😀') == 0
	assert emoji_category('🐶') == 2
	assert emoji_category('🍔') == 3
	assert emoji_category('🇺🇸') == 8
}

fn test_splice_emoji_at_the_caret() {
	assert splice_emoji('hi', 1, '😀', true) == 'h😀i'
	assert splice_emoji('hi', 0, '😀', true) == '😀hi'
	assert splice_emoji('hi', 1, '😀', false) == 'hi😀'
	assert splice_emoji('', 0, '😀', true) == '😀'
}

fn test_recent_emoji_moves_to_front() {
	assert recent_emoji(['a', 'b'], 'b') == ['b', 'a']
	assert recent_emoji([], 'a') == ['a']
	assert recent_emoji(['a'], 'a') == ['a']
}
