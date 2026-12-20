// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

// Swiping a message bubble: right replies, left goes back.

enum SwipeDirection {
	left
	right
}

// parse_swipe_event reads what the native backends send for a message swipe:
// "swipe_<direction>:message_actions:<message id>".
fn parse_swipe_event(id string) ?(SwipeDirection, int) {
	if id.starts_with('swipe_left:message_actions:') {
		return .left, id.all_after_last(':').int()
	}
	if id.starts_with('swipe_right:message_actions:') {
		return .right, id.all_after_last(':').int()
	}
	return none
}

fn handle_swipe_event(mut a App, id string) {
	direction, message_id := parse_swipe_event(id) or { return }
	match direction {
		.left { go_back(mut a) }
		.right { begin_reply(mut a, message_id) }
	}
}
