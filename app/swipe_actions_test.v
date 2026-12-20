// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

fn test_parse_swipe_event_reads_message_swipes() {
	left_direction, left_id := parse_swipe_event('swipe_left:message_actions:7') or {
		assert false
		return
	}
	assert left_direction == .left && left_id == 7
	right_direction, right_id := parse_swipe_event('swipe_right:message_actions:12') or {
		assert false
		return
	}
	assert right_direction == .right && right_id == 12
}

fn test_parse_swipe_event_ignores_other_actions() {
	assert parse_swipe_event('reply:7') == none
	assert parse_swipe_event('swipe_left:other:7') == none
	assert parse_swipe_event('swipe_up:message_actions:7') == none
	assert parse_swipe_event('') == none
}
